# frozen_string_literal: true

# Shared helpers: project identification, card map, run_cmd, run_agent, signatures, model detection.

require "English"
require "shellwords"
require "openssl"
CLI_PROVIDERS_DIR = File.join(BRAINIAC_DIR, "cli-providers")

# An absolute binary path that no longer exists (e.g. a stale mise command-wrapper) would make
# spawn fail with ENOENT. Fall back to the bare name so PATH lookup finds the current install.
def resolve_cli_binary(binary)
  return binary unless binary.is_a?(String) && binary.start_with?("/") && !File.exist?(binary)

  LOG.warn "CLI binary #{binary} not found — falling back to PATH lookup for #{File.basename(binary)}"
  File.basename(binary)
end

# Load a CLI provider config from ~/.brainiac/cli-providers/<name>.json.
# Returns a hash with normalized keys, or {} if not found.
def load_cli_provider(provider_name)
  return {} unless provider_name

  provider_file = File.join(CLI_PROVIDERS_DIR, "#{provider_name}.json")
  return {} unless File.exist?(provider_file)

  raw = JSON.parse(File.read(provider_file))
  config = {
    "agent_cli" => resolve_cli_binary(raw["binary"]),
    "agent_cli_args" => raw["default_args"],
    "agent_model_flag" => raw["model_flag"],
    "agent_model" => raw["agent_model"],
    "agent_effort_flag" => raw["effort_flag"],
    "agent_effort" => raw["agent_effort"],
    "allowed_models" => raw["models"],
    "allowed_efforts" => raw["efforts"]
  }
  # agent_flag: how the agent identity is passed (default: "--agent").
  # Set to null/false in provider JSON to suppress passing agent name entirely.
  # We must preserve the key even when nil so merges don't lose the "no agent flag" intent.
  config["agent_flag"] = raw.key?("agent_flag") ? raw["agent_flag"] : "--agent"
  # prompt_mode: "stdin" (default) or "flag" — how the prompt is delivered.
  config["prompt_mode"] = raw["prompt_mode"] || "stdin"
  # Copy optional fields from raw config when present.
  # Each field controls a specific CLI behavior — see comments in the template.
  %w[prompt_flag readonly_args list_models_command resume_flag resume_args resume_id_flag new_session_id_flag
     session_list_command session_id_field session_directory_field session_updated_field
     session_list_path session_dir output_last_message_flag cwd_flag config_override_flag
     effort_config_key effort_map title_flag heaviness_probe settings_model_cmd stream_args stream_format
     subagents].each do |key|
    next unless raw[key]
    next if raw[key].respond_to?(:empty?) && raw[key].empty?

    config[key] = raw[key]
  end
  # Compact nil values except agent_flag (which uses nil to mean "don't pass agent name")
  agent_flag_value = config["agent_flag"]
  config.compact!
  config["agent_flag"] = agent_flag_value if raw.key?("agent_flag")
  config
rescue JSON::ParserError => e
  LOG.warn "Failed to parse CLI provider '#{provider_name}': #{e.message}"
  {}
end

# Run a CLI provider's list_models_command and return the parsed model list.
# Returns an array of model hashes on success, or nil on failure.
# Each model hash contains at least: "model_id" (or "slug"/"model_name"), and optionally "description", etc.
def list_models_for_provider(provider_name)
  config = load_cli_provider(provider_name)
  return nil if config.empty?

  command = config["list_models_command"]
  return nil unless command && !command.empty?

  stdout, stderr, status = Open3.capture3(command)
  unless status.success?
    LOG.warn "list_models_command for '#{provider_name}' failed (exit #{status.exitstatus}): #{stderr.strip}"
    return nil
  end

  parse_list_models_output(stdout)
rescue StandardError => e
  LOG.warn "Failed to run list_models_command for '#{provider_name}': #{e.message}"
  nil
end

require_relative "model_parser"

# Resolve CLI config for a project by merging provider defaults with project overrides.
# Priority: cli_provider_override > agent-level cli_provider > project-level cli_provider >
# brainiac.json default_cli_provider > DEFAULT_PROJECT
def resolve_project_cli_config(project_config, cli_provider_override: nil, agent_name: nil)
  # Determine which CLI provider to use (priority: override > agent > project > default)
  provider_name = cli_provider_override
  provider_name ||= agent_cli_provider_for(agent_name) if agent_name
  provider_name ||= project_config["cli_provider"]
  provider_name ||= default_cli_provider

  provider_config = load_cli_provider(provider_name)

  DEFAULT_PROJECT.merge(provider_config).merge(project_config).tap do |resolved|
    # If an override or agent-level provider was used, it should win over the
    # project-level cli_provider's config. Re-apply the override provider on top.
    resolved.merge!(provider_config) if provider_name && provider_name != project_config["cli_provider"]
  end
end

# Get the cli_provider configured at the agent level in agents.json.
def agent_cli_provider_for(agent_name)
  return nil unless agent_name

  key = agent_name.downcase.gsub(/[^a-z0-9-]/, "-")
  entry = AGENT_REGISTRY[key]
  return nil unless entry.is_a?(Hash)

  entry["cli_provider"]
end

# Detect CLI provider override from inline [cli:X] tag or card tags.
# Returns the provider name (e.g. "grok") or nil.
def detect_cli_provider(text: "", tags: [])
  # Inline tag: [cli:grok] — works in any channel
  inline = inline_cli_provider_tag(text)
  return inline if inline

  # Plugin hook: let plugins detect from their own metadata (e.g., card tags)
  results = Brainiac.emit(:detect_cli_provider, text: text, tags: tags)
  plugin_result = results.compact.first
  return plugin_result if plugin_result

  nil
end

# The provider named by an inline [cli:X] tag in text, or nil. Text only — no plugin hooks.
def inline_cli_provider_tag(text)
  text.to_s.match(/\[cli:(\w+)\]/i)&.[](1)&.downcase
end

def default_project_key
  # Find the project marked as default
  default = PROJECTS.find { |_key, config| config["default"] == true }
  default ? default[0] : nil
end

def identify_project_by_repo(repo_full_name)
  return nil if PROJECTS.empty?

  PROJECTS.each do |project_key, config|
    return [project_key, config] if config["github_repo"] == repo_full_name
  end

  # Fall back to default project if configured
  default_key = default_project_key
  if default_key
    LOG.info "No project matched GitHub repo '#{repo_full_name}', falling back to default project '#{default_key}'"
    return [default_key, PROJECTS[default_key]]
  end

  nil
end

def load_work_item_map
  return {} unless File.exist?(WORK_ITEM_MAP_FILE)

  raw = JSON.parse(File.read(WORK_ITEM_MAP_FILE))
  migrate_work_item_map(raw)
rescue JSON::ParserError
  {}
end

def save_work_item_map(map)
  File.write(WORK_ITEM_MAP_FILE, JSON.pretty_generate(map))
end

# Migrate old-format work item maps (keyed by Fizzy card internal ID with flat structure)
# to the new source-agnostic format (keyed by work item ID with sources hash).
# Old format: { "fizzy-uuid" => { "number" => 42, "branch" => "...", "worktree" => "...", "project" => "...", "agent" => "..." } }
# New format: { "wi-abc123" => { "id" => "wi-...", "branch" => "...", "worktree" => "...",
#   "project" => "...", "agent" => "...", "sources" => { "fizzy" => { ... } } } }
def migrate_work_item_map(raw)
  return raw if raw.empty?

  # Detect: if any entry has a "sources" key, it's already new format (or mixed)
  # If none have "sources", it's entirely old format
  needs_migration = raw.values.any? { |v| v.is_a?(Hash) && !v.key?("sources") }
  return raw unless needs_migration

  migrated = {}
  raw.each do |key, entry|
    next unless entry.is_a?(Hash)

    if entry.key?("sources")
      # Already new format
      migrated[key] = entry
    else
      # Old format — migrate. Generate a work item ID from the branch or card number.
      work_item_id = generate_work_item_id(branch: entry["branch"], card_number: entry["number"])
      migrated[work_item_id] = {
        "id" => work_item_id,
        "branch" => entry["branch"],
        "worktree" => entry["worktree"],
        "project" => entry["project"],
        "agent" => entry["agent"],
        "sources" => {
          "fizzy" => {
            "card_internal_id" => key,
            "card_number" => entry["number"]
          }
        }
      }
      # Preserve PR tracking if it exists
      migrated[work_item_id]["sources"]["github"] = { "prs" => entry["prs"] } if entry["prs"]
    end
  end
  migrated
end

# Generate a deterministic work item ID from available identifiers.
# Priority: branch name (universal join key), then card number fallback.
def generate_work_item_id(branch: nil, card_number: nil)
  if branch
    "wi-#{Digest::SHA256.hexdigest(branch)[0..7]}"
  elsif card_number
    "wi-card-#{card_number}"
  else
    "wi-#{SecureRandom.hex(4)}"
  end
end

# Find a work item by its branch name. Returns [work_item_id, info] or nil.
# This is the primary lookup method — branch is the universal join key.
def find_work_item_by_branch(branch)
  return nil unless branch

  map = load_work_item_map
  map.each do |work_item_id, info|
    next unless info.is_a?(Hash) && info["branch"] == branch

    return [work_item_id, info]
  end
  nil
end

# Find a work item by its ID. Returns the info hash or nil.
def find_work_item_by_id(work_item_id)
  return nil unless work_item_id

  map = load_work_item_map
  map[work_item_id]
end

# Find a work item by a Fizzy card internal ID (for backward compat with Fizzy plugin).
# Returns [work_item_id, info] or nil.
def find_work_item_by_card(card_internal_id)
  return nil unless card_internal_id

  map = load_work_item_map
  map.each do |work_item_id, info|
    next unless info.is_a?(Hash)

    fizzy_source = info.dig("sources", "fizzy")
    next unless fizzy_source && fizzy_source["card_internal_id"] == card_internal_id

    return [work_item_id, info]
  end
  nil
end

# Find a work item by worktree path. Returns [work_item_id, info] or nil.
# Compares realpaths so symlink worktrees still match.
def find_work_item_by_worktree(worktree)
  return nil unless worktree

  target = path_for_compare(worktree)
  return nil unless target

  map = load_work_item_map
  map.each do |work_item_id, info|
    next unless info.is_a?(Hash) && info["worktree"]
    next unless path_for_compare(info["worktree"]) == target

    return [work_item_id, info]
  end
  nil
end

def path_for_compare(path)
  return nil unless path

  File.realpath(path)
rescue StandardError
  File.expand_path(path.to_s)
end

# Key used in work_item["cli_sessions"] — the CLI binary basename (e.g. "opencode").
def cli_session_key(agent_cli)
  return nil if agent_cli.nil? || agent_cli.to_s.empty?

  File.basename(agent_cli.to_s)
end

# Stored OpenCode/CLI session id for this work item + CLI, or nil.
def cli_session_id_for(agent_cli:, worktree: nil, work_item_id: nil)
  key = cli_session_key(agent_cli)
  return nil unless key

  info = find_work_item_by_id(work_item_id) if work_item_id
  info ||= find_work_item_by_worktree(worktree)&.last
  info&.dig("cli_sessions", key)
end

# Persist a CLI session id on the work item, keyed by CLI binary name.
# Returns true if stored, false if no matching work item.
def update_work_item_cli_session(agent_cli:, session_id:, worktree: nil, work_item_id: nil) # rubocop:disable Naming/PredicateMethod
  key = cli_session_key(agent_cli)
  return false unless key && session_id && !session_id.to_s.empty?

  map = load_work_item_map
  target_id = work_item_id
  target_id ||= find_work_item_by_worktree(worktree)&.first
  return false unless target_id && map[target_id]

  map[target_id]["cli_sessions"] ||= {}
  map[target_id]["cli_sessions"][key] = session_id.to_s
  save_work_item_map(map)
  LOG.info "[WorkItem] Stored #{key} session #{session_id} on #{target_id}"
  true
end

# Register a new work item or update an existing one.
# Returns the work item ID.
def register_work_item(branch:, worktree: nil, project: nil, agent: nil, source: nil, source_data: {})
  map = load_work_item_map

  # Normalize source to a string key — callers may pass a symbol (e.g. :fizzy).
  # The sources hash is JSON-serialized with string keys, so mixing symbol and
  # string keys produces a "duplicate key" error in JSON.pretty_generate.
  source = source.to_s if source

  # Check if a work item already exists for this branch
  existing_id = nil
  map.each do |wid, info|
    if info.is_a?(Hash) && info["branch"] == branch
      existing_id = wid
      break
    end
  end

  work_item_id = existing_id || generate_work_item_id(branch: branch)

  if existing_id
    # Update existing entry — merge in new source, update worktree/agent if provided
    map[work_item_id]["worktree"] = worktree if worktree
    map[work_item_id]["agent"] = agent if agent
    map[work_item_id]["sources"] = normalize_source_keys(map[work_item_id]["sources"])
    map[work_item_id]["sources"][source] = source_data if source
  else
    # Create new entry
    map[work_item_id] = {
      "id" => work_item_id,
      "branch" => branch,
      "worktree" => worktree,
      "project" => project,
      "agent" => agent,
      "sources" => source ? { source => source_data } : {}
    }
  end

  save_work_item_map(map)
  work_item_id
end

# Update dispatch overrides on a work item (cli_provider, model, effort, profile).
# Non-nil values are stored; nil values leave the existing override untouched.
# Keys listed in clear: (e.g. [:model]) are removed from the stored overrides.
# Returns true if the work item was found and updated, false otherwise.
def update_work_item_overrides(cli_provider: nil, model: nil, effort: nil, profile: nil, work_item_id: nil, branch: nil, # rubocop:disable Naming/PredicateMethod
                               clear: [])
  map = load_work_item_map

  target_id = work_item_id
  unless target_id
    map.each do |wid, info|
      if info.is_a?(Hash) && info["branch"] == branch
        target_id = wid
        break
      end
    end
  end

  return false unless target_id && map[target_id]

  overrides = map[target_id]["overrides"] || {}
  overrides["cli_provider"] = cli_provider if cli_provider
  overrides["model"] = model if model
  overrides["effort"] = effort if effort
  overrides["profile"] = profile if profile
  Array(clear).each { |key| overrides.delete(key.to_s) }
  overrides.compact!

  if overrides.empty?
    map[target_id].delete("overrides")
  else
    map[target_id]["overrides"] = overrides
  end

  save_work_item_map(map)
  LOG.info "[WorkItem] Updated overrides for #{target_id}: #{overrides}" unless overrides.empty?
  true
end

# Retrieve dispatch overrides for a work item.
# Returns a hash (may be empty) with keys like "cli_provider", "model", "effort".
def work_item_overrides_for(work_item_id: nil, branch: nil)
  map = load_work_item_map

  target_id = work_item_id
  unless target_id
    map.each do |wid, info|
      if info.is_a?(Hash) && info["branch"] == branch
        target_id = wid
        break
      end
    end
  end

  return {} unless target_id && map[target_id]

  map[target_id]["overrides"] || {}
end

# Resolve dispatch overrides for a work item, merging stored overrides with
# inline tags from the current message. Inline tags take priority and are
# persisted for future dispatches.
#
# Parameters:
#   work_item_id: or branch: — identifies the work item
#   inline_cli_provider: — [cli:X] from current message (nil if not specified)
#   inline_model: — resolved model from current message (nil if not specified)
#   inline_effort: — [effort:X] from current message (nil if not specified)
#   inline_profile: — [profile:X]/[p:X] from current message (nil if not specified)
#
# A profile sticks to the work item like model/effort do: [p:k+] once and every later
# untagged reply keeps running on k+ until a different [p:X] (e.g. [p:q]) replaces it.
# Unknown profile names are never persisted, so a typo can't pin a work item to a
# profile that doesn't exist (profile_spawn_env ignores it for this dispatch too).
#
# A stored model is a provider-specific ID (kiro's "opus" is "claude-opus-4.5", claude's is
# "opus"), so switching providers with [cli:X] drops it and the new provider's default
# applies, unless the same message also carries a model tag. default_cli_provider: is the
# provider a work item with no stored cli_provider was running on; without it, any inline
# [cli:X] on such a work item counts as a switch.
#
# Returns: { cli_provider:, model:, effort:, profile: } (each String or nil)
def resolve_work_item_overrides(work_item_id: nil, branch: nil, inline_cli_provider: nil, inline_model: nil, inline_effort: nil,
                                inline_profile: nil, default_cli_provider: nil)
  stored = work_item_overrides_for(work_item_id: work_item_id, branch: branch)
  inline_profile = inline_profile&.to_s&.downcase
  persist_profile = inline_profile && profile_entry(inline_profile) ? inline_profile : nil
  switched = cli_provider_switched?(inline_cli_provider, stored["cli_provider"] || default_cli_provider)
  stored_model = switched ? nil : stored["model"]

  # Inline tags override stored values
  resolved = {
    cli_provider: inline_cli_provider || stored["cli_provider"],
    model: inline_model || stored_model,
    effort: inline_effort || stored["effort"],
    profile: inline_profile || stored["profile"]
  }

  # Persist any new inline overrides to the work item for future dispatches
  new_overrides = { cli_provider: inline_cli_provider, model: inline_model, effort: inline_effort,
                    profile: persist_profile }.compact
  new_overrides[:clear] = [:model] if switched && !inline_model && stored["model"]

  update_work_item_overrides(work_item_id: work_item_id, branch: branch, **new_overrides) if new_overrides.any? && (work_item_id || branch)

  resolved
end

# True when an inline [cli:X] names a different provider than the one previously in use.
def cli_provider_switched?(inline_cli_provider, previous_cli_provider)
  !inline_cli_provider.nil? && inline_cli_provider != previous_cli_provider
end

# One-stop override resolution for a dispatch: parses [cli:X]/[model]/[effort:X]/[p:X] from
# the message text (and plugin card tags), merges them with the work item's stored overrides,
# and persists any new inline values. The model and effort are resolved against the provider
# that will actually run (inline > stored > agent/project default), so a [sonnet] tag can't be
# looked up in the wrong provider's model map. Plugins should prefer this over calling
# detect_model/detect_effort and resolve_work_item_overrides by hand.
#
# Returns: { cli_provider:, model:, explicit_model:, effort:, profile: }
#   cli_provider is nil when nothing overrides the agent/project default.
#   explicit_model is true when the model came from a tag (see detect_model_explicit).
def resolve_dispatch_overrides(project_config, text: "", tags: [], agent_name: nil, work_item_id: nil, branch: nil)
  stored = work_item_overrides_for(work_item_id: work_item_id, branch: branch)
  inline_cli = detect_cli_provider(text: text, tags: tags)
  default_cli = agent_cli_provider_for(agent_name) || project_config["cli_provider"]
  effective_cli = inline_cli || stored["cli_provider"]

  model, explicit_model = detect_model_explicit(project_config, tags: tags, text: text,
                                                                cli_provider_override: effective_cli, agent_name: agent_name)
  effort, explicit_effort = detect_effort_explicit(project_config, tags: tags, text: text,
                                                                   cli_provider_override: effective_cli, agent_name: agent_name)

  resolved = resolve_work_item_overrides(work_item_id: work_item_id, branch: branch, inline_cli_provider: inline_cli,
                                         inline_model: explicit_model ? model : nil,
                                         inline_effort: explicit_effort ? effort : nil,
                                         inline_profile: detect_profile(text: text, tags: tags),
                                         default_cli_provider: default_cli)
  # Nothing tagged or stored (or the stored model was dropped by a switch): use the
  # effective provider's defaults, already resolved above.
  resolved[:model] ||= model
  resolved[:effort] ||= effort
  resolved[:explicit_model] = explicit_model
  resolved
end

# Add or update a source on an existing work item.
# Returns true if the work item was found and updated, false otherwise.
def register_work_item_source(source:, source_data:, work_item_id: nil, branch: nil) # rubocop:disable Naming/PredicateMethod
  map = load_work_item_map

  # Normalize source to a string key — callers may pass a symbol (e.g. :fizzy).
  # See register_work_item for why mixing symbol/string keys breaks JSON serialization.
  source = source.to_s if source

  # Find by ID or branch
  target_id = work_item_id
  unless target_id
    map.each do |wid, info|
      if info.is_a?(Hash) && info["branch"] == branch
        target_id = wid
        break
      end
    end
  end

  return false unless target_id && map[target_id]

  map[target_id]["sources"] = normalize_source_keys(map[target_id]["sources"])
  map[target_id]["sources"][source] = source_data
  save_work_item_map(map)
  true
end

# Normalize a work item's sources hash so all keys are strings. Guards against
# a previously-corrupted in-memory hash that mixed symbol and string keys
# (e.g. both :fizzy and "fizzy"), which would otherwise crash JSON serialization.
# A later entry (symbol source just written) wins over an existing string entry.
def normalize_source_keys(sources)
  return {} unless sources.is_a?(Hash)

  sources.each_with_object({}) do |(key, value), acc|
    acc[key.to_s] = value
  end
end

def slugify(title, max_length: 40)
  title.downcase.gsub(/[^a-z0-9\s-]/, "").strip.gsub(/\s+/, "-").slice(0, max_length).chomp("-")
end

def run_cmd(*cmd, chdir:, env: {})
  LOG.info "Running: #{cmd.join(" ")} (in #{chdir})"
  stdout, stderr, status = Open3.capture3(env, *cmd, chdir: chdir)
  raise "Command failed (#{cmd.first}): #{stderr}" unless status.success?

  stdout
end

# Cards that have been merged to main — skip Needs Review moves for these.
# Keyed by card number (string), value is Time. Entries expire after 10 minutes.
MERGED_CARDS = {}
MERGED_CARDS_MUTEX = Mutex.new

def mark_work_item_merged(card_number)
  MERGED_CARDS_MUTEX.synchronize { MERGED_CARDS[card_number.to_s] = Time.now }
end

def work_item_merged?(card_number)
  MERGED_CARDS_MUTEX.synchronize do
    ts = MERGED_CARDS[card_number.to_s]
    ts && (Time.now - ts < 600)
  end
end

# Returns a formatted string suitable for injection into the prompt, or ''
# if the fetch fails (agent can still fetch manually as a fallback).
PREFETCH_COMMENT_LIMIT = 15
COMMENT_BODY_TRUNCATE_LENGTH = 500
CARD_CONTEXT_CACHE = {}
CARD_CONTEXT_CACHE_TTL = 60 # seconds

# Fetch recent comments for a card. Returns array of text parts.

# Extract the last N meaningful lines from an agent log for crash reporting.
def extract_crash_snippet(log_file, max_lines: 20)
  return nil unless log_file && File.exist?(log_file)

  lines = File.readlines(log_file).map { |l| l.gsub(/\e\[[0-9;]*[a-zA-Z]/, "").rstrip }.reject(&:empty?).last(max_lines)
  lines&.join("\n")
rescue StandardError => e
  LOG.warn "[CrashNotify] Could not read log: #{e.message}"
  nil
end

# Detect when an agent exited cleanly (exit 0) but produced no usable response.
# This covers cases the crash path misses because the exit code is 0 — most notably a
# CLI that prints a request/usage-limit notice and exits without doing any work.
#
# Returns a short human-readable reason string when the session yielded no response,
# or nil when the session did produce output (i.e. nothing to surface).
#
# @param log_file [String, nil] Path to the agent's log file
# @param output_content [String, nil] Structured output captured via --output-last-message, if any
NO_OUTPUT_LIMIT_PATTERNS = [
  /\bmonthly request limit reached\b/i,
  /\brequest limit reached\b/i,
  /\busage limit\b/i,
  /\brate limit(?:ed|ing)?\b/i,
  /\bquota (?:exceeded|reached)\b/i,
  /\btoo many requests\b/i
].freeze

def detect_no_output_reason(log_file, output_content)
  # If we captured a structured response, the session clearly produced output.
  return nil if output_content && !output_content.strip.empty?

  tail = extract_crash_snippet(log_file, max_lines: 40)
  return nil if tail.nil?

  limit_line = tail.lines.map(&:strip).reverse.find do |line|
    NO_OUTPUT_LIMIT_PATTERNS.any? { |re| line.match?(re) }
  end
  return "hit a request/usage limit: #{limit_line}" if limit_line

  # No structured output and no recognizable limit notice. Treat a log that carries no
  # assistant text as "produced no response" so the channel isn't left silent. We can't
  # parse every CLI's transcript here, so this is best-effort: only flag when the log is
  # effectively empty of content beyond startup/boilerplate lines.
  meaningful = tail.lines.map(&:strip).reject do |line|
    line.empty? ||
      line.start_with?("---", "▸") ||
      line.match?(/all tools are now trusted/i) ||
      line.match?(/mcp server did not load/i) ||
      line.match?(/agents can sometimes do unexpected things/i) ||
      line.match?(%r{learn more at https?://}i)
  end
  return "produced no response (log contained no agent output)" if meaningful.empty?

  nil
end

# Surface a clean-exit-but-no-response session to the originating channel. Reuses the
# crash notification delivery path (the :agent_crashed hook) so plugins deliver it the
# same way they deliver failures, but frames it as "no response" rather than a crash.
def notify_agent_no_output(reason:, log_file:, agent_name:, source:, source_context:, project_config:)
  agent_display = agent_name || "Agent"
  snippet = extract_crash_snippet(log_file)

  handled = Brainiac.emit(:agent_crashed,
                          exit_status: 0, log_file: log_file, agent_name: agent_display,
                          source: source, source_context: source_context, project_config: project_config,
                          snippet: snippet, no_output: true, no_output_reason: reason)

  if handled.any?
    LOG.info "[NoOutput] #{agent_display} #{reason} — notified via #{source}"
  else
    LOG.warn "[NoOutput] #{agent_display} #{reason} but no plugin handled notification (source: #{source})"
  end
rescue StandardError => e
  LOG.error "[NoOutput] Unexpected error: #{e.message}"
end

# Notify the originating channel that an agent crashed.
# source: :github, :discord, or plugin-registered sources
# source_context: hash with channel-specific info needed to post the notification
def notify_agent_crash(exit_status:, log_file:, agent_name:, source:, source_context:, project_config:)
  agent_display = agent_name || "Agent"
  snippet = extract_crash_snippet(log_file)

  # Emit to plugins — they handle their own channel-specific delivery
  handled = Brainiac.emit(:agent_crashed,
                          exit_status: exit_status, log_file: log_file, agent_name: agent_display,
                          source: source, source_context: source_context, project_config: project_config,
                          snippet: snippet)

  # If no plugin handled it, log a warning
  LOG.warn "[CrashNotify] Agent crashed but no plugin handled notification (source: #{source})" unless handled.any?
rescue StandardError => e
  LOG.error "[CrashNotify] Unexpected error: #{e.message}"
end

# Check if a prior CLI session exists in the given directory for the specified CLI binary.
# This prevents resume attempts when the CLI provider changed (e.g., [cli:grok] in a thread
# started by kiro-cli) or when the session was started on a different machine.
# session_dir: optional centralized session directory (e.g. ~/.codex/sessions) for CLIs
# that store session state globally rather than per-project.
def prior_session_exists?(chdir, agent_cli, session_dir: nil)
  return false unless chdir && agent_cli

  cli_name = File.basename(agent_cli)

  # Centralized session storage (e.g. Codex stores sessions in ~/.codex/sessions/).
  # Search session files for ones that match the working directory (cwd field in session metadata).
  if session_dir
    expanded_session_dir = File.expand_path(session_dir)
    return centralized_session_matches_cwd?(expanded_session_dir, chdir) if File.directory?(expanded_session_dir)
  end

  # Check for CLI-specific session markers:
  # - grok uses .grok/ directory for session state
  # - kiro-cli uses .kiro-cli/ or similar
  # - Generic fallback: check tmp/ for agent logs from this CLI
  session_dir_local = File.join(chdir, ".#{cli_name}")
  return true if File.directory?(session_dir_local)

  # Fallback: look for recent session logs in tmp/ that suggest this CLI ran here before.
  # This covers CLIs that don't leave a dotdir but do leave logs via brainiac. The logs
  # don't say which CLI wrote them, so only trust them when the last-CLI marker says it was this one.
  tmp_dir = File.join(chdir, "tmp")
  return false unless File.directory?(tmp_dir)
  return false unless last_cli_for(chdir) == cli_name

  Dir.glob(File.join(tmp_dir, "agent-*.log")).any? do |log|
    # Only count logs from the last 24 hours as valid "resumable" sessions
    File.mtime(log) > Time.now - 86_400
  end
rescue StandardError
  false
end

# Marker recording which CLI binary last ran in a directory (written by run_agent).
def last_cli_marker_path(chdir)
  File.join(chdir, "tmp", ".brainiac-last-cli")
end

def last_cli_for(chdir)
  return nil unless chdir

  name = File.read(last_cli_marker_path(chdir)).strip
  name.empty? ? nil : name
rescue StandardError
  nil
end

def record_last_cli(chdir, agent_cli)
  key = cli_session_key(agent_cli)
  return unless chdir && key

  FileUtils.mkdir_p(File.join(chdir, "tmp"))
  File.write(last_cli_marker_path(chdir), key)
rescue StandardError => e
  LOG.warn "[Dispatch] Could not record last CLI for #{chdir}: #{e.message}"
end

# True when a different CLI ran in this directory more recently than agent_cli.
# A switched-to CLI never saw the other provider's turns, so resuming its own (older)
# session would hand it a lean prompt with a stale or empty history. Start fresh instead
# and let the full prompt (memory file + source context) carry the conversation.
def cli_switched_since_last_run?(chdir, agent_cli)
  last = last_cli_for(chdir)
  key = cli_session_key(agent_cli)
  !last.nil? && !key.nil? && last != key
end

# Check if a centralized session directory has sessions matching the given cwd.
# Supports CLIs that store sessions as .jsonl files in date-partitioned directories (YYYY/MM/DD/)
# with a first-line JSON metadata object containing a "payload.cwd" field.
# Only considers sessions from the last 24 hours as resumable.
#
# Performance note: Dir.glob("**/*.jsonl") stats every file in the session directory before
# filtering by mtime. This is fine for typical usage (days/weeks of sessions) but could slow
# down if the directory accumulates months of files. The 24-hour mtime cutoff limits actual
# I/O (only recent files are read), but the glob itself still walks the full tree.
def centralized_session_matches_cwd?(session_base_dir, target_cwd)
  # Only check recent session files (last 24 hours) to avoid scanning the full history
  cutoff = Time.now - 86_400
  target_cwd_resolved = begin
    File.realpath(target_cwd)
  rescue StandardError
    target_cwd
  end

  Dir.glob(File.join(session_base_dir, "**", "*.jsonl")).any? do |session_file|
    next unless File.mtime(session_file) > cutoff

    # Read just the first line to get session_meta with cwd
    first_line = begin
      File.open(session_file, &:readline)
    rescue StandardError
      next
    end
    meta = begin
      JSON.parse(first_line)
    rescue StandardError
      next
    end
    session_cwd = meta.dig("payload", "cwd")
    next unless session_cwd

    session_cwd_resolved = begin
      File.realpath(session_cwd)
    rescue StandardError
      session_cwd
    end
    session_cwd_resolved == target_cwd_resolved
  end
rescue StandardError
  false
end

# Public helper: check if resume is viable for a given project + CLI provider combo.
# Plugins MUST use this method (not check resolved["resume_flag"] directly) to decide
# whether a session can be resumed. This handles both flag-based resume (e.g. kiro --resume,
# grok -c) and subcommand-based resume (e.g. codex exec resume --last).
#
# Call this BEFORE building the prompt to decide between:
#   - render_resume_prompt (lean, for resumable sessions)
#   - render_prompt with full context (for non-resumable sessions)
#
# Returns true if the CLI supports resume AND a prior session exists in the working directory.
# When this returns false, plugins should use render_prompt with thread history as card_context
# so the agent gets full context even though this is a follow-up message.
def resume_viable?(project_config:, cli_provider: nil, agent_name: nil, chdir: nil, profile: nil)
  resolved = resolve_project_cli_config(project_config, cli_provider_override: cli_provider, agent_name: agent_name)
  chdir ||= resolved["repo_path"]
  return false if cli_switched_since_last_run?(chdir, resolved["agent_cli"])
  return stored_cli_session_viable?(resolved, chdir, env: session_lookup_env(agent_name, profile, chdir)) if resolved["resume_id_flag"]
  return false unless resolved["resume_flag"] || resolved["resume_args"]

  prior_session_exists?(chdir, resolved["agent_cli"], session_dir: resolved["session_dir"])
end

# The env the next dispatch in chdir will run under, as far as session storage goes:
# the agent's env with the profile on top (the one asked for, else the work item's
# stored one). A profile can point the CLI at another account's home, and a session
# only exists in the account that ran it, so session lookups must use the same env.
def session_lookup_env(agent_name, profile, chdir)
  profile ||= find_work_item_by_worktree(chdir)&.last&.dig("overrides", "profile")
  profile_spawn_env(agent_env_for(agent_name), profile)
end

# True when this CLI resumes by session id AND the work item has a still-existing id.
# env is the env the resumed run will get: the id must exist in that account.
def stored_cli_session_viable?(resolved, chdir, env: {})
  session_id = cli_session_id_for(agent_cli: resolved["agent_cli"], worktree: chdir)
  return false if session_id.to_s.empty?
  return true unless resolved["session_list_command"]

  sessions = list_cli_sessions(resolved["session_list_command"], env: env, chdir: chdir, **session_list_fields(resolved))
  return false unless sessions

  sessions.any? { |s| s["id"] == session_id }
end

# Determine whether a session resume should actually happen.
# Called by run_agent — plugins should NOT call this directly; pass `resume: true` to run_agent.
#
# Returns:
#   - :resume_args — when the provider uses subcommand-based resume (build_agent_cmd replaces default_args)
#   - String (the resume flag) — when the provider uses flag-based resume (appended to cmd)
#   - false — when resume was not requested or not viable
def resolve_resume(resume, resolved, chdir, session_id: nil)
  return false unless resume

  if cli_switched_since_last_run?(chdir, resolved["agent_cli"])
    LOG.info "[Dispatch] CLI switched from #{last_cli_for(chdir)} to #{resolved["agent_cli"]} in #{chdir} — starting fresh session"
    return false
  end

  if resolved["resume_id_flag"]
    id = session_id.to_s.empty? ? cli_session_id_for(agent_cli: resolved["agent_cli"], worktree: chdir) : session_id
    if id.to_s.empty?
      LOG.info "[Dispatch] Resume requested but no stored #{resolved["agent_cli"]} session for #{chdir} — starting fresh"
      return false
    end
    return { "flag" => resolved["resume_id_flag"], "id" => id }
  end

  return false unless resolved["resume_flag"] || resolved["resume_args"]
  if prior_session_exists?(chdir, resolved["agent_cli"], session_dir: resolved["session_dir"])
    # Return :resume_args when the provider uses subcommand-based resume (e.g. Codex exec resume)
    return resolved["resume_args"] ? :resume_args : resolved["resume_flag"]
  end

  LOG.info "[Dispatch] Resume requested but not viable for #{resolved["agent_cli"]} in #{chdir} — starting fresh session"
  false
end

# Some CLIs (e.g. claude/grok --session-id) let the caller name a new session up front.
# Mint a UUID whenever we start fresh — including after a provider switch, when an older
# stored id exists — so the stored id always points at the latest session for this CLI.
def mint_cli_session_id(resolved, resuming:)
  return nil if resuming
  return nil unless resolved["new_session_id_flag"]

  SecureRandom.uuid
end

# Decide resume vs. fresh start for this dispatch, then record this CLI as the last
# one to run here. Returns [should_resume, minted_session_id].
def prepare_cli_session(resume, resolved, chdir)
  stored_session = cli_session_id_for(agent_cli: resolved["agent_cli"], worktree: chdir)
  # Auto-resume: only if the provider supports it AND a prior session exists for this CLI here.
  should_resume = resolve_resume(resume, resolved, chdir, session_id: stored_session)
  minted_session_id = mint_cli_session_id(resolved, resuming: should_resume)
  record_last_cli(chdir, resolved["agent_cli"])
  [should_resume, minted_session_id]
end

# Check if intent detection says to skip dispatching the agent.
# Returns true if the message should be skipped, false otherwise.
# Only runs if a raw message is provided, an agent is named, and intent is enabled.
def intent_skip?(message, agent_name:, source: nil, channel: nil, context: nil)
  return false unless message && agent_name && intent_config["enabled"]

  # Some channels always require a response (e.g. PR comments are inherently directed at the agent).
  bypass_channels = intent_config["bypass_channels"] || %w[github]
  intent_channel = channel || source&.to_s || "conversation"
  return false if bypass_channels.any? { |bc| intent_channel.to_s.downcase.include?(bc) }

  unless check_intent(message, agent_name: agent_name, channel: intent_channel, context: context)
    LOG.info "[Intent] Skipping dispatch for #{agent_name} — message classified as not requiring response"
    return true
  end

  false
end

# Dispatch an agent CLI process. Plugins call this with `resume: true` to request session
# continuation — the method internally resolves whether to use flag-based resume (appending
# e.g. --resume or -c) or subcommand-based resume (replacing default_args with resume_args).
# Plugins should NOT build their own resume logic; pass `resume: true` and let core handle it.
def run_agent(prompt, project_config:, chdir: nil, log_name: "agent", model: nil, effort: nil, agent_name: nil, card_number: nil, comment_id: nil,
              source: nil, source_context: {}, skip_column_move: false, cli_provider: nil, resume: false,
              message: nil, channel: nil, context: nil, env: {}, profile: nil, explicit_model: nil)
  # Intent gate: if a raw message is provided, check whether the agent should respond.
  return nil if intent_skip?(message, agent_name: agent_name, source: source, channel: channel, context: context)

  resolved = resolve_project_cli_config(project_config, cli_provider_override: cli_provider, agent_name: agent_name)
  chdir ||= resolved["repo_path"]
  explicit_model = model_explicit?(model, explicit_model)
  model ||= resolved["agent_model"]
  effort ||= resolved["agent_effort"]
  agent_config_name = agent_name&.downcase&.gsub(/[^a-z0-9-]/, "-")

  work_item_id = find_work_item_by_worktree(chdir)&.first
  should_resume, minted_session_id = prepare_cli_session(resume, resolved, chdir)

  # Pre-dispatch hook — plugins can prep the working directory (e.g., copy config files, clean up)
  Brainiac.emit(:pre_dispatch, chdir: chdir, project_config: project_config, agent_name: agent_name)

  timestamp = Time.now.strftime("%Y%m%d-%H%M%S")
  log_file = File.join(chdir, "tmp/agent-#{log_name}-#{timestamp}.log")
  FileUtils.mkdir_p(File.dirname(log_file))

  prompt_file = write_agent_prompt_file(fill_subagent_prompt(prompt, resolved, model: model), log_name, timestamp)
  output_file = prepare_output_file(resolved, log_name, timestamp)

  cmd = build_agent_cmd(resolved, agent_config_name: agent_config_name, model: model, effort: effort,
                                  prompt_file: prompt_file, resume: should_resume,
                                  output_file: output_file, chdir: chdir, title: work_item_id,
                                  new_session_id: minted_session_id)
  append_stream_args(cmd, resolved)
  # Profile env (named bundle, e.g. an alternate kiro-cli account) layers between
  # agent env and the explicit `env:` passed in. An explicitly-requested profile
  # wins over agent env; the default profile is only a fallback. See profiles.rb.
  spawn_env = session_identity_env(agent_name, log_name, profile_spawn_env(agent_env_for(agent_name), profile)).merge(env)

  # For providers that use settings_model_cmd instead of a --model flag (e.g. kiro-cli,
  # which requires `kiro-cli settings chat.defaultModel <name>`), apply the model to
  # the provider's settings store before spawning. The write runs under spawn_env so it
  # targets the correct account's KIRO_HOME. No-op when model_flag is non-empty.
  apply_settings_model(model, resolved, spawn_env, explicit: explicit_model)

  log_agent_launch(resolved: resolved, chdir: chdir, log_file: log_file, prompt_file: prompt_file,
                   output_file: output_file, cmd: cmd, should_resume: should_resume,
                   spawn_env: spawn_env, agent_name: agent_name)

  project_key_for_restart = PROJECTS.find { |_k, v| v == project_config }&.first
  head_before, status_before = capture_git_state(chdir) if project_key_for_restart == "brainiac"

  started_at = Time.now
  stdin_redirect = (resolved["prompt_mode"] || "stdin") == "stdin" ? { in: prompt_file } : {}
  pid, formatter = spawn_agent_process(spawn_env, cmd, resolved,
                                       chdir: chdir, log_file: log_file, stdin_redirect: stdin_redirect)

  spawn_completion_watcher(
    pid: pid, formatter: formatter, agent_cli: resolved["agent_cli"], agent_config_name: agent_config_name,
    agent_name: agent_name, log_file: log_file, log_name: log_name,
    prompt_file: prompt_file, chdir: chdir, source: source,
    source_context: source_context, project_config: project_config,
    card_number: card_number, skip_column_move: skip_column_move,
    output_file: output_file, resolved: resolved, minted_session_id: minted_session_id,
    head_before: head_before, status_before: status_before,
    project_key_for_restart: project_key_for_restart, model: model, started_at: started_at,
    profile: effective_profile_name(profile), requested_profile: profile
  )

  LOG.info "#{resolved["agent_cli"]} started (pid: #{pid}, agent: #{agent_config_name || "default"}, " \
           "model: #{model || "default"}), tail -f #{log_file}"

  [pid, log_file]
end

# Adds the env vars that tell tools the agent runs which session they are in
# (`brainiac report` reads them) underneath the agent's own env.
def session_identity_env(agent_name, session, agent_env = {})
  { "BRAINIAC_AGENT" => agent_name, "BRAINIAC_SESSION" => session }.compact.transform_values(&:to_s).merge(agent_env)
end

# stream_args (e.g. claude's --output-format stream-json) only apply to run_agent, where
# output goes to a log. ask_agent shares build_agent_cmd and needs plain text on stdout.
def append_stream_args(cmd, resolved)
  cmd.concat(resolved["stream_args"].split) if resolved["stream_args"]
end

STREAM_FORMATTER_PATH = File.expand_path("stream_formatter.rb", __dir__)
# How long to wait for the formatter to drain after the agent exits. It normally sees EOF
# right away, but a background process the agent left running can hold the pipe open.
STREAM_FORMATTER_DRAIN_SECONDS = 10

# Start the agent with its output going to log_file. When the provider sets stream_format,
# the agent writes to a pipe instead and a separate formatter process turns the JSONL into
# readable lines in the log. Both are plain child processes, so they outlive a server restart
# the same way the agent alone does. Returns [agent_pid, formatter_waiter_or_nil].
def spawn_agent_process(spawn_env, cmd, resolved, chdir:, log_file:, stdin_redirect:)
  return [spawn(spawn_env, *cmd, chdir: chdir, **stdin_redirect, out: [log_file, "w"], err: %i[child out]), nil] unless resolved["stream_format"]

  reader, writer = IO.pipe
  formatter_pid = spawn(RbConfig.ruby, STREAM_FORMATTER_PATH, resolved["stream_format"],
                        in: reader, out: [log_file, "w"], err: %i[child out])
  pid = spawn(spawn_env, *cmd, chdir: chdir, **stdin_redirect, out: writer, err: writer)
  [pid, Process.detach(formatter_pid)]
ensure
  reader&.close
  writer&.close
end

# Spawn a background thread that waits for the agent process to finish and runs completion handling.
def spawn_completion_watcher(**ctx)
  formatter = ctx.delete(:formatter)
  thread = Thread.new do
    Process.wait(ctx[:pid])
    # Let the formatter finish writing the log before completion reads it. It runs in its
    # own waiter thread, so $CHILD_STATUS here still belongs to the agent.
    formatter&.join(STREAM_FORMATTER_DRAIN_SECONDS)
    handle_agent_completion(**ctx)
  end
  # Without this, an unrescued exception anywhere in handle_agent_completion silently
  # kills the thread and is never logged — which previously hid completion-path failures
  # (e.g. a step raising before session history was archived).
  thread.report_on_exception = true
  thread
end

# Log the details of an agent launch (command, prompt/output files, injected env).
def log_agent_launch(resolved:, chdir:, log_file:, prompt_file:, output_file:, cmd:, should_resume:, spawn_env:, agent_name:)
  LOG.info "Running #{resolved["agent_cli"]} in #{chdir}, logging to #{log_file}"
  LOG.info "Prompt: #{prompt_file} | Output: #{output_file || "none"} | Command: #{cmd.join(" ")}#{" (resuming session)" if should_resume}"
  return if spawn_env.empty?

  LOG.info "Injecting #{spawn_env.size} env var(s) for agent #{agent_name}: #{spawn_env.keys.join(", ")}"
end

# Write agent prompt to a temp file, return path.
def write_agent_prompt_file(prompt, log_name, timestamp)
  prompt_dir = File.join(BRAINIAC_DIR, "tmp")
  FileUtils.mkdir_p(prompt_dir)
  prompt_file = File.join(prompt_dir, "prompt-#{log_name}-#{timestamp}.md")
  File.write(prompt_file, prompt)
  prompt_file
end

# Generate output file path for structured output capture (--output-last-message).
# Returns nil if the provider doesn't support it.
def prepare_output_file(resolved, log_name, timestamp)
  return nil unless resolved["output_last_message_flag"]

  output_dir = File.join(BRAINIAC_DIR, "tmp", "output")
  FileUtils.mkdir_p(output_dir)
  File.join(output_dir, "agent-#{log_name}-#{timestamp}.md")
end

# Read the structured output file written by the agent CLI (--output-last-message).
# Returns the file content as a string, or nil if the file doesn't exist or is empty.
def read_output_file(output_file)
  return nil unless output_file && File.exist?(output_file)

  content = File.read(output_file).strip
  if content.empty?
    LOG.info "[Output] Output file exists but is empty: #{output_file}"
    return nil
  end

  LOG.info "[Output] Captured structured output (#{content.bytesize} bytes) from #{output_file}"
  content
rescue StandardError => e
  LOG.warn "[Output] Failed to read output file #{output_file}: #{e.message}"
  nil
end

# Build the CLI command array for an agent invocation.
# When prompt_file is provided and prompt_mode is "flag", appends the prompt as a CLI argument.
# When resume is truthy and the provider has a resume_flag, adds it to continue the last session.
# When resume is :resume_args, uses resume_args as the args instead of default_args (subcommand-based resume).
# When output_file is provided and the provider has output_last_message_flag, appends it.
# When chdir is provided and the provider has a cwd_flag, appends it so the CLI
# itself switches to the working directory (e.g. `codex -C /path/to/project`).
# rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
def build_agent_cmd(resolved, agent_config_name: nil, model: nil, effort: nil, prompt_file: nil, resume: false,
                    output_file: nil, chdir: nil, title: nil, new_session_id: nil)
  cmd = [resolved["agent_cli"]]
  # cwd_flag: pass the working directory as a CLI argument (e.g. -C for Codex CLI).
  # This is added early so it appears before subcommands/args (global option).
  cmd.push(resolved["cwd_flag"], chdir) if resolved["cwd_flag"] && chdir
  # agent_flag controls how the agent identity is passed. Defaults to "--agent".
  # Provider configs can set it to a different flag or null to suppress entirely.
  agent_flag = resolved.key?("agent_flag") ? resolved["agent_flag"] : "--agent"
  cmd.push(agent_flag, agent_config_name) if agent_flag && agent_config_name
  # When resuming via subcommand (resume_args), replace default_args entirely.
  # e.g. "exec --full-auto" becomes "exec resume --last --full-auto"
  args = resume == :resume_args && resolved["resume_args"] ? resolved["resume_args"] : resolved["agent_cli_args"]
  cmd.concat(args.split)
  append_model_to_cmd(cmd, model, resolved)
  append_effort_to_cmd(cmd, effort, resolved) if effort
  cmd.push(resolved["title_flag"], title) if title && resolved["title_flag"]
  if new_session_id && resolved["new_session_id_flag"] && !(resume.is_a?(Hash) || resume.is_a?(String) || resume == :resume_args)
    cmd.push(resolved["new_session_id_flag"], new_session_id)
  end
  append_resume_to_cmd(cmd, resume)
  # prompt_mode: "flag" passes the prompt file path via the configured prompt_flag (e.g. --prompt-file).
  cmd.push(resolved["prompt_flag"], prompt_file) if prompt_file && resolved["prompt_mode"] == "flag" && resolved["prompt_flag"]
  # output_last_message_flag: capture the agent's final message to a file (e.g. codex exec -o <path>).
  cmd.push(resolved["output_last_message_flag"], output_file) if output_file && resolved["output_last_message_flag"]
  cmd
end

# Append the --model flag when a valid model ID is resolved for this provider.
# "auto" means "let the CLI choose" — skip passing it unless the provider maps it.
def append_model_to_cmd(cmd, model, resolved)
  return unless model && resolved["agent_model_flag"] && !resolved["agent_model_flag"].empty?

  allowed = resolved["allowed_models"] || {}
  # If the model is a key in allowed_models, use the mapped value (e.g. "auto" -> "o4-mini").
  # This handles cases where different projects use "auto" but each CLI provider maps it differently.
  effective_model = allowed.key?(model) ? allowed[model] : model
  is_known = allowed.value?(effective_model) || allowed.key?(effective_model)
  if is_known
    cmd.push(resolved["agent_model_flag"], effective_model)
  else
    LOG.warn "[Model] Dropping model '#{model}': not in #{resolved["agent_cli"]}'s model map; using the CLI's default"
  end
end

# A model is only "explicit" if the caller actually supplied one (i.e. it came from a
# tag) AND flagged it explicit. A nil model means we'll fall back to the project default,
# which must never be treated as explicit — otherwise no-tag dispatches would write it.
def model_explicit?(model, explicit_flag)
  explicit_flag && !model.nil?
end

# When a provider uses settings_model_cmd instead of a runtime --model flag,
# run that command synchronously before spawning the agent so the correct model
# is already persisted in the provider's settings dir (e.g. KIRO_HOME/settings/cli.json).
#
# WARNING: this write is sticky. It changes the account's default for every later
# dispatch, not just this one, so a tag in one thread leaks into unrelated threads.
# Only use it for CLIs with no per-run model flag. kiro-cli supports --model and
# should use "model_flag": "--model" instead.
#
# Only fires when:
#   - model_flag is absent or empty (the provider doesn't support runtime model selection)
#   - settings_model_cmd is configured on the provider
#   - a model was resolved (nil model = let the account default stand)
#
# The `explicit` flag decides whether "auto" gets written:
#   - explicit == true  → the model came from an inline/card tag ([opus], [auto], ...).
#     ALWAYS write it, including "auto" — an explicit [auto] is a deliberate reset that
#     clears a polluted default back to the account's no-preference state.
#   - explicit == false → the model is the project's default fallback (no tag given).
#     Skip "auto" (writing it would clobber each account's per-account default on every
#     no-tag dispatch). A non-auto default still writes, preserving prior behavior.
#   - explicit == nil   → caller didn't specify (older/other call sites). Treat as
#     not-explicit for safety — same as the pre-existing "skip auto" behavior.
#
# spawn_env is passed in so the command runs under the same env as the agent
# (picks up KIRO_HOME, XDG_DATA_HOME, etc.) — ensuring the write goes to the right
# account's settings dir. With per-profile KIRO_HOME the write is isolated to that
# account, so concurrent dispatches on different profiles never race.
def apply_settings_model(model, resolved, spawn_env, explicit: nil)
  return unless model
  return if resolved["agent_model_flag"] && !resolved["agent_model_flag"].empty?

  settings_cmd = resolved["settings_model_cmd"]
  return unless settings_cmd.is_a?(Array) && settings_cmd.length >= 2

  allowed = resolved["allowed_models"] || {}
  effective_model = allowed.key?(model) ? allowed[model] : model
  is_known = allowed.value?(effective_model) || allowed.key?(effective_model)
  return unless is_known
  # "auto" only writes when it was an explicit tag (used as a reset). A defaulted
  # "auto" is skipped so no-tag dispatches never overwrite an account's default.
  return if effective_model == "auto" && !explicit

  full_cmd = settings_cmd + [effective_model]
  LOG.info "Pre-dispatch: setting model via #{full_cmd.join(" ")} (env: #{spawn_env.keys.join(", ")})"
  system(spawn_env, *full_cmd)
end

# Resume via --session <id> (OpenCode), a bare flag (grok -c), or resume_args (already applied).
def append_resume_to_cmd(cmd, resume)
  case resume
  when Hash
    flag = resume["flag"] || resume[:flag]
    id = resume["id"] || resume[:id]
    cmd.push(flag, id) if flag && id
  when String
    cmd.push(resume)
  end
end
# rubocop:enable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity

# Map a Brainiac effort level through the provider's effort_map (if any).
# Returns the mapped level, or the original level if no mapping exists.
def map_effort_level(effort, resolved)
  return nil unless effort

  effort_map = resolved["effort_map"]
  return effort unless effort_map

  effort_map[effort] || effort
end

# Append effort flags to a command array based on provider config.
# Handles both dedicated effort flags (--effort high) and config overrides (-c 'key="value"').
def append_effort_to_cmd(cmd, effort, resolved)
  return unless effort

  mapped_effort = map_effort_level(effort, resolved)
  return unless mapped_effort

  if resolved["effort_config_key"]
    flag = resolved["config_override_flag"] || "-c"
    cmd.push(flag, "#{resolved["effort_config_key"]}=\"#{mapped_effort}\"")
  elsif resolved["agent_effort_flag"] && !resolved["agent_effort_flag"].empty?
    cmd.push(resolved["agent_effort_flag"], mapped_effort)
  end
end

# Parse a CLI session list as JSON, ignoring non-JSON prefixes (e.g. mise).
# Normalizes OpenCode `{id, directory, updated}` and kiro `{sessionId, cwd, updatedAt}`
# (including kiro's `[{cwd, sessions: [...]}]` envelopes) into a flat array of
# `{ "id", "directory", "updated" }` hashes. Provider JSON can override field names.
def parse_session_list_output(output, id_field: nil, directory_field: nil, updated_field: nil, list_path: nil)
  return nil if output.nil? || output.strip.empty?

  json_start = output.index("[") || output.index("{")
  return nil unless json_start

  data = JSON.parse(output[json_start..])
  rows = data.is_a?(Array) ? data : Array(data["sessions"] || data["data"])
  return nil unless rows.is_a?(Array)

  flatten_session_rows(rows, id_field: id_field, directory_field: directory_field,
                             updated_field: updated_field, list_path: list_path)
rescue JSON::ParserError
  nil
end

def flatten_session_rows(rows, id_field: nil, directory_field: nil, updated_field: nil, list_path: nil)
  nested_key = list_path.to_s.empty? ? "sessions" : list_path
  fields = { id_field: id_field, directory_field: directory_field, updated_field: updated_field }
  rows.flat_map do |row|
    next [] unless row.is_a?(Hash)

    nested = row[nested_key]
    if nested.is_a?(Array)
      parent_dir = session_value(row, directory_field, %w[directory dir cwd])
      nested.filter_map { |item| normalize_session_row(item, parent_dir: parent_dir, **fields) }
    else
      [normalize_session_row(row, **fields)].compact
    end
  end
end

def normalize_session_row(row, id_field: nil, directory_field: nil, updated_field: nil, parent_dir: nil)
  return nil unless row.is_a?(Hash)

  id = session_value(row, id_field, %w[id sessionId session_id])
  return nil if id.to_s.empty?

  {
    "id" => id.to_s,
    "directory" => session_value(row, directory_field, %w[directory dir cwd]) || parent_dir,
    "updated" => session_value(row, updated_field, %w[updated time_updated updatedAt updated_at]) || 0
  }
end

def session_value(row, explicit_field, fallbacks)
  return row[explicit_field] if explicit_field && !explicit_field.to_s.empty? && row.key?(explicit_field)

  fallbacks.each { |key| return row[key] if row.key?(key) }
  nil
end

def session_list_fields(resolved)
  {
    id_field: resolved["session_id_field"],
    directory_field: resolved["session_directory_field"],
    updated_field: resolved["session_updated_field"],
    list_path: resolved["session_list_path"]
  }
end

# Runs the provider's session list command under env and in chdir, the way the agent
# itself ran: a profile's env selects the account, and some CLIs (kiro) list only the
# sessions of the directory they are run from.
def list_cli_sessions(command, env: {}, chdir: nil, **fields)
  options = chdir && File.directory?(chdir) ? { chdir: chdir } : {}
  stdout, stderr, status = Open3.capture3(env || {}, command, **options)
  unless status.success?
    LOG.warn "[Session] session_list_command failed (exit #{status.exitstatus}): #{stderr.strip}"
    return nil
  end

  parse_session_list_output(stdout, **fields)
end

# Most recently updated session whose directory matches chdir.
# If no session has a directory (CLI already scoped the list to cwd), pick the newest overall.
# If sessions do name directories and none is chdir, there is no session for chdir: nil,
# never another directory's session.
def select_session_id_for_directory(sessions, chdir)
  return nil if sessions.nil? || sessions.empty?

  with_ids = sessions.select { |session| session.is_a?(Hash) && !session["id"].to_s.empty? }
  return nil if with_ids.empty?

  if chdir
    target = path_for_compare(chdir)
    matching = with_ids.select { |session| session["directory"] && path_for_compare(session["directory"]) == target }
    return nil if matching.empty? && with_ids.any? { |session| session["directory"] }

    with_ids = matching unless matching.empty?
  end

  newest = with_ids.max_by { |session| session["updated"] || 0 }
  newest && newest["id"]
end

# After a run, remember the CLI session id on the work item so later dispatches
# can pass --session/--resume-id <id> instead of continuing whichever session was last globally.
def capture_cli_session_id(resolved:, chdir:, minted_session_id: nil, env: {})
  if minted_session_id
    update_work_item_cli_session(agent_cli: resolved["agent_cli"], session_id: minted_session_id, worktree: chdir)
    return
  end
  return unless resolved["session_list_command"] && resolved["resume_id_flag"]

  sessions = list_cli_sessions(resolved["session_list_command"], env: env, chdir: chdir, **session_list_fields(resolved))
  session_id = select_session_id_for_directory(sessions, chdir)
  unless session_id
    LOG.info "[Session] No CLI session found for #{chdir}"
    return
  end

  update_work_item_cli_session(agent_cli: resolved["agent_cli"], session_id: session_id, worktree: chdir)
end

def handle_agent_completion(**ctx)
  agent_exit_status = $CHILD_STATUS.exitstatus
  agent_signaled = $CHILD_STATUS.signaled?
  LOG.info "#{ctx[:agent_cli]} finished (pid: #{ctx[:pid]}, exit: #{agent_exit_status})"

  notify_crash_if_needed(ctx, agent_exit_status, agent_signaled)

  # Read structured output if the provider wrote to an output file (--output-last-message).
  output_content = read_output_file(ctx[:output_file])

  capture_session_id_if_possible(ctx)

  # Emit lifecycle hook — plugins handle post-session actions (e.g., plugin moves card, appends footer)
  Brainiac.emit(:agent_completed,
                card_number: ctx[:card_number] || ctx[:source_context]&.dig(:card_number),
                exit_status: agent_exit_status,
                signaled: agent_signaled,
                agent_name: ctx[:agent_name],
                chdir: ctx[:chdir],
                source: ctx[:source],
                source_context: ctx[:source_context],
                project_config: ctx[:project_config],
                skip_column_move: ctx[:skip_column_move],
                prompt_file: ctx[:prompt_file],
                output_file: ctx[:output_file],
                output_content: output_content)

  # Clean up the output file after hook emission (content already captured above).
  FileUtils.rm_f(ctx[:output_file]) if ctx[:output_file]

  run_post_completion_steps(ctx, exit_status: agent_exit_status, signaled: agent_signaled, output_content: output_content)
end

# Independent, best-effort steps that run after the lifecycle hook. Each is isolated via
# completion_step so a failure in one (e.g. a raising notify path) can't abort the rest —
# notably session-history archival, which must always run regardless of earlier steps.
def run_post_completion_steps(ctx, exit_status:, signaled:, output_content:)
  # Clean exit (0) but no usable response — e.g. the CLI hit a request/usage limit and
  # bailed without doing work. The crash path only fires on non-zero exits, so this would
  # otherwise be silent. Surface it to the originating channel.
  completion_step("notify_no_output") do
    notify_no_output_if_needed(ctx, exit_status: exit_status, signaled: signaled, output_content: output_content)
  end

  # Durable session history — record every finished session to disk (survives restarts),
  # including provider-specific "heaviness" (context window usage + credits). Best-effort.
  completion_step("archive_session_history") do
    archive_session_history(ctx: ctx, exit_status: exit_status, signaled: signaled)
  end

  completion_step("qmd_update") { run_qmd_update(ctx[:agent_config_name]) }
  completion_step("skill_candidate") { log_skill_candidate(ctx[:log_file]) }
  completion_step("brain_push") { brain_push(message: "#{ctx[:agent_config_name] || "agent"}: #{ctx[:log_name]}") }
  # check_brainiac_restart(ctx[:head_before], ctx[:status_before], ctx[:chdir], ctx[:project_key_for_restart], ctx[:agent_config_name])
end

# Run an independent post-completion step, logging and swallowing any failure so one
# broken step (e.g. a plugin-facing call raising) can't abort the remaining steps —
# notably session-history archival, which must not depend on earlier steps succeeding.
def completion_step(name)
  yield
rescue StandardError => e
  LOG.error "[Completion] step '#{name}' failed: #{e.class}: #{e.message}"
  LOG.error "[Completion]   #{e.backtrace.first(3).join("\n  ")}" if e.backtrace
  nil
end

# Surface a clean-exit session that produced no response, pulling fields from the
# completion context. Only fires for exit 0 (non-zero already goes through the crash
# path) with a source to notify. Extracted from handle_agent_completion.
def notify_no_output_if_needed(ctx, exit_status:, signaled:, output_content:)
  return unless ctx[:source]
  return if signaled
  return unless exit_status&.zero?

  reason = detect_no_output_reason(ctx[:log_file], output_content)
  return unless reason

  notify_agent_no_output(
    reason: reason, log_file: ctx[:log_file], agent_name: ctx[:agent_name],
    source: ctx[:source], source_context: ctx[:source_context], project_config: ctx[:project_config]
  )
end

# Capture the CLI session id after a run, if the provider and working dir are known.
def capture_session_id_if_possible(ctx)
  return unless ctx[:resolved] && ctx[:chdir]

  # The same agent + profile env the run was spawned with, so the list comes from its account.
  env = profile_spawn_env(agent_env_for(ctx[:agent_name]), ctx[:requested_profile])
  capture_cli_session_id(resolved: ctx[:resolved], chdir: ctx[:chdir], minted_session_id: ctx[:minted_session_id], env: env)
end

# Notify plugins of a crashed agent session (non-zero exit, not signaled).
def notify_crash_if_needed(ctx, agent_exit_status, agent_signaled)
  return unless ctx[:source] && agent_exit_status && agent_exit_status != 0 && !agent_signaled

  notify_agent_crash(
    exit_status: agent_exit_status, log_file: ctx[:log_file],
    agent_name: ctx[:agent_name], source: ctx[:source], source_context: ctx[:source_context],
    project_config: ctx[:project_config]
  )
end

# Run `qmd update` to reindex the brain after a session, logging the outcome.
def run_qmd_update(agent_config_name)
  qmd_out, qmd_status = Open3.capture2e("qmd", "update")
  if qmd_status.success?
    LOG.info "[Brain] qmd update completed after #{agent_config_name || "agent"} session"
  else
    LOG.warn "[Brain] qmd update failed: #{qmd_out.strip}"
  end
end

# Log whether the session qualifies for skill extraction (agent nudged via reflection prompt).
def log_skill_candidate(log_file)
  skill_candidate = detect_skill_candidate(log_file)
  return unless skill_candidate[:extract]

  LOG.info "[Skills] Session qualifies for skill extraction " \
           "(#{skill_candidate[:tool_calls]} tool calls, #{skill_candidate[:error_patterns]} error patterns) " \
           "— agent was nudged via reflection prompt"
end

def check_brainiac_restart(head_before, status_before, chdir, project_key_for_restart, agent_config_name)
  return unless project_key_for_restart == "brainiac" && head_before

  head_after, status_after = capture_git_state(chdir)
  if head_after != head_before || status_after != (status_before || "")
    queue_brainiac_restart(agent_config_name || "agent")
  else
    LOG.info "[Brainiac] #{agent_config_name || "agent"} session on brainiac had no changes — skipping restart"
  end
end

def detect_model(project_config, tags: [], text: "", cli_provider_override: nil, agent_name: nil)
  detect_model_explicit(project_config, tags: tags, text: text,
                                        cli_provider_override: cli_provider_override, agent_name: agent_name).first
end

# Like detect_model, but also reports whether the model came from an EXPLICIT source
# (an inline [model] tag or a card tag) versus the project's default fallback.
#
# Returns [model_string, explicit_bool].
#   explicit == true  → the user asked for this model via a tag ([opus], [auto], etc.)
#   explicit == false → no tag matched; the value is the project's agent_model default
#
# This distinction is load-bearing for apply_settings_model: an explicit tag should
# always write the provider's default-model setting (even "auto", used as a reset),
# while a fell-back-to-default value must NOT write — otherwise every no-tag dispatch
# would clobber each account's per-account default back to the project default.
def detect_model_explicit(project_config, tags: [], text: "", cli_provider_override: nil, agent_name: nil)
  # Without an explicit override, a [cli:X] in the same text picks the model map (so
  # "[cli:claude] [sonnet]" resolves through claude's map), then the agent's provider.
  effective_cli_provider = cli_provider_override || inline_cli_provider_tag(text) || agent_cli_provider_for(agent_name)
  resolved = resolve_project_cli_config(project_config, cli_provider_override: effective_cli_provider, agent_name: agent_name)
  allowed_models = resolved["allowed_models"] || {}
  return [resolved["agent_model"], false] if allowed_models.empty?

  if (match = text.match(/\[(\w+)\]/))
    key = match[1].downcase
    return [allowed_models[key], true] if allowed_models.key?(key)
  end

  tags.each do |tag|
    key = (tag.is_a?(Hash) ? tag["name"] : tag).to_s.downcase
    return [allowed_models[key], true] if allowed_models.key?(key)
  end

  [resolved["agent_model"], false]
end

# Detect effort level from inline tags [effort:high] or card tags (effort-high).
# Returns the effort level string (e.g. "high") or nil.
# If the requested level isn't supported by the current model, returns the closest
# lower level from allowed_efforts.
def detect_effort(project_config, tags: [], text: "", cli_provider_override: nil, agent_name: nil)
  detect_effort_explicit(project_config, tags: tags, text: text,
                                         cli_provider_override: cli_provider_override, agent_name: agent_name).first
end

# Like detect_effort, but returns [level, explicit_bool] where explicit is true only when
# the level came from an [effort:X] tag or a plugin's card tag (not the provider default).
def detect_effort_explicit(project_config, tags: [], text: "", cli_provider_override: nil, agent_name: nil)
  effective_cli_provider = cli_provider_override || inline_cli_provider_tag(text) || agent_cli_provider_for(agent_name)
  resolved = resolve_project_cli_config(project_config, cli_provider_override: effective_cli_provider, agent_name: agent_name)
  allowed = resolved["allowed_efforts"] || %w[low medium high xhigh max]

  # Inline tag: [effort:high] — works in any channel
  if (match = text.match(/\[effort:(\w+)\]/i))
    level = match[1].downcase
    return [resolve_effort_level(level, allowed), true] if allowed.include?(level)
  end

  # Plugin hook: let plugins detect from their own metadata (e.g., card tags)
  results = Brainiac.emit(:detect_effort, tags: tags, allowed: allowed)
  plugin_result = results.compact.first
  return [resolve_effort_level(plugin_result, allowed), true] if plugin_result

  [resolved["agent_effort"], false]
end

# Detect a profile ([profile:X]/[p:X]) from inline text OR card tags.
#
# A profile is a named env bundle (e.g. an alternate kiro-cli account via
# XDG_DATA_HOME/KIRO_HOME) — see profiles.rb. This mirrors detect_model/detect_effort:
# it checks inline text first, then falls back to card tags. Without the tag path,
# adding a `p:k+` chip to a Fizzy card was silently ignored (only inline title text
# was honored), so dispatches ran on the default profile.
#
# Card tags can be named either "profile:X"/"p:X" (colon form, matches inline syntax)
# or a bare "X" that happens to be a known profile name.
# Returns the lowercased profile name or nil.
def detect_profile(text: "", tags: [])
  # Inline tag: [profile:k+] / [p:k+] — works in any channel
  inline = parse_inline_tags(text.to_s)[:profile]
  return inline if inline

  known = defined?(PROFILES) ? PROFILES : {}

  tags.each do |tag|
    name = (tag.is_a?(Hash) ? tag["name"] : tag).to_s.strip.downcase
    next if name.empty?

    # "profile:k+" or "p:k+" colon form
    if (m = name.match(/\A(?:profile|p):(.+)\z/))
      return m[1].strip
    end

    # bare tag that matches a configured profile name (e.g. a "k+" chip)
    return name if known.key?(name)
  end

  nil
end

# If a level isn't in allowed_efforts, return the closest lower level.
def resolve_effort_level(level, allowed)
  all_levels = %w[low medium high xhigh max]
  return level if allowed.include?(level)

  idx = all_levels.index(level)
  return nil unless idx

  # Walk down to find closest supported lower level
  idx.downto(0) { |i| return all_levels[i] if allowed.include?(all_levels[i]) }
  nil
end

def notify_unauthorized(action, creator_name, card_info)
  security_alert("unauthorized:#{action}", "Unauthorized: #{creator_name} triggered #{action} on #{card_info}")
end

# --- Access control and security alerts ---

# Headers a tunnel or reverse proxy adds. A request carrying any of them did
# not start on this machine, whatever its Host header or source address says:
# ngrok and cloudflared both connect from loopback.
FORWARDED_REQUEST_HEADERS = %w[
  HTTP_X_FORWARDED_FOR HTTP_X_FORWARDED_HOST HTTP_X_FORWARDED_PROTO HTTP_FORWARDED
  HTTP_X_REAL_IP HTTP_CF_CONNECTING_IP HTTP_CF_RAY HTTP_TRUE_CLIENT_IP
].freeze
LOCAL_HOSTS = ["localhost", "127.0.0.1", "[::1]", "::1"].freeze
LOOPBACK_ADDRESS = /\A(127\.\d+\.\d+\.\d+|::1|::ffff:127\.\d+\.\d+\.\d+)\z/
SECURITY_ALERT_INTERVAL = 600
SECURITY_ALERTS = { mutex: Mutex.new, sent: {} }.freeze

# True only for a request made on this machine, straight to the server (CLI,
# waybar, daemon). Anything that came through a tunnel or proxy is remote.
def local_request?(env)
  return false if FORWARDED_REQUEST_HEADERS.any? { |header| !env[header].to_s.empty? }
  return false unless env["REMOTE_ADDR"].to_s.match?(LOOPBACK_ADDRESS)

  LOCAL_HOSTS.include?(env["HTTP_HOST"].to_s.downcase.sub(/:\d+\z/, ""))
end

# Where a request claims to come from, for logs and alerts.
def request_origin(env)
  %w[HTTP_CF_CONNECTING_IP HTTP_X_FORWARDED_FOR HTTP_X_REAL_IP REMOTE_ADDR].each do |header|
    value = env[header].to_s.split(",").first.to_s.strip
    return value[0, 64] unless value.empty?
  end
  "unknown"
end

# Decide an admin API / dashboard request. Returns :ok, :no_token (remote
# request and no dashboard_token configured, so nothing remote is allowed) or
# :bad_token.
def admin_access(env, provided, token: DASHBOARD_TOKEN)
  return :ok if local_request?(env)
  return :no_token if token.to_s.empty?

  provided = provided.to_s
  token = token.to_s
  matches = provided.bytesize == token.bytesize && OpenSSL.fixed_length_secure_compare(provided, token)
  matches ? :ok : :bad_token
end

# Tell the operator someone tried something they are not allowed to do: a log
# line every time, plus the desktop notification command and a "security"
# notification at most once per SECURITY_ALERT_INTERVAL per kind, because public
# tunnel URLs get scanned and a scan must not become a notification storm.
def security_alert(kind, message, now: Time.now.to_i)
  LOG.warn "[Security] #{message}"
  due = SECURITY_ALERTS[:mutex].synchronize do
    last = SECURITY_ALERTS[:sent][kind.to_s]
    next false if last && now - last < SECURITY_ALERT_INTERVAL

    SECURITY_ALERTS[:sent][kind.to_s] = now
    true
  end
  return false unless due

  # Argument list, never a shell string: the message carries text from outside.
  system(*Shellwords.split(NOTIFICATION_COMMAND), message.to_s) if NOTIFICATION_COMMAND
  send_notification(:security, "🚨 #{message}") if respond_to?(:send_notification, true)
  true
rescue StandardError => e
  LOG.error "[Security] Alert failed: #{e.message}"
  false
end
