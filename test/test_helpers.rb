# frozen_string_literal: true

require_relative "test_helper"

class TestHelpers < Minitest::Test
  def test_slugify_basic
    assert_equal "hello-world", slugify("Hello World")
  end

  def test_slugify_strips_special_chars
    assert_equal "fix-bug-in-login", slugify("Fix bug in login!")
  end

  def test_slugify_truncates_to_max_length
    long_title = "a" * 100
    result = slugify(long_title, max_length: 40)
    assert_operator result.length, :<=, 40
  end

  def test_identify_project_by_repo
    key, config = identify_project_by_repo("stowzilla/marketplace")
    assert_equal "marketplace", key
    assert_equal "/home/test/Code/marketplace", config["repo_path"]
  end

  def test_identify_project_by_repo_not_found_falls_to_default
    key, _config = identify_project_by_repo("someorg/unknown-repo")
    assert_equal "brainiac", key
  end

  def test_load_work_item_map_empty_when_no_file
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    assert_equal({}, load_work_item_map)
  end

  def test_save_and_load_work_item_map_new_format
    work_item_id = "wi-12345678"
    map = {
      work_item_id => {
        "id" => work_item_id,
        "branch" => "fizzy-42-test",
        "worktree" => "/tmp/test-worktree",
        "project" => "marketplace",
        "agent" => "Sherlock",
        "sources" => {
          "fizzy" => { "card_internal_id" => "card-abc", "card_number" => 42 }
        }
      }
    }
    save_work_item_map(map)
    loaded = load_work_item_map
    assert_equal work_item_id, loaded[work_item_id]["id"]
    assert_equal "fizzy-42-test", loaded[work_item_id]["branch"]
    assert_equal 42, loaded[work_item_id]["sources"]["fizzy"]["card_number"]
  end

  def test_migrate_old_format_work_item_map
    old_map = {
      "fizzy-uuid-123" => {
        "number" => 42,
        "branch" => "fizzy-42-fix-login",
        "worktree" => "/tmp/marketplace--fizzy-42-fix-login",
        "project" => "marketplace",
        "agent" => "Sherlock"
      }
    }
    save_work_item_map(old_map)
    loaded = load_work_item_map

    # Should have exactly one entry, with a generated work item ID
    assert_equal 1, loaded.size
    entry = loaded.values.first
    assert_equal "fizzy-42-fix-login", entry["branch"]
    assert_equal "/tmp/marketplace--fizzy-42-fix-login", entry["worktree"]
    assert_equal "marketplace", entry["project"]
    assert_equal "Sherlock", entry["agent"]
    assert_equal "fizzy-uuid-123", entry["sources"]["fizzy"]["card_internal_id"]
    assert_equal 42, entry["sources"]["fizzy"]["card_number"]
    assert entry["id"].start_with?("wi-")
  end

  def test_migrate_old_format_preserves_prs
    old_map = {
      "fizzy-uuid-456" => {
        "number" => 10,
        "branch" => "fizzy-10-add-feature",
        "worktree" => "/tmp/test",
        "project" => "brainiac",
        "agent" => "Robin",
        "prs" => [{ "number" => 5, "url" => "https://github.com/org/repo/pull/5" }]
      }
    }
    save_work_item_map(old_map)
    loaded = load_work_item_map

    entry = loaded.values.first
    assert_equal [{ "number" => 5, "url" => "https://github.com/org/repo/pull/5" }], entry["sources"]["github"]["prs"]
  end

  def test_find_work_item_by_branch
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    register_work_item(branch: "discord-bugfixes-123", worktree: "/tmp/wt", project: "brainiac", agent: "Galen")

    result = find_work_item_by_branch("discord-bugfixes-123")
    refute_nil result
    work_item_id, info = result
    assert work_item_id.start_with?("wi-")
    assert_equal "discord-bugfixes-123", info["branch"]
    assert_equal "Galen", info["agent"]
  end

  def test_find_work_item_by_branch_not_found
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    assert_nil find_work_item_by_branch("nonexistent-branch")
  end

  def test_find_work_item_by_id
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid = register_work_item(branch: "test-branch", project: "brainiac", agent: "Sherlock")

    info = find_work_item_by_id(wid)
    refute_nil info
    assert_equal "test-branch", info["branch"]
  end

  def test_find_work_item_by_card
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    register_work_item(
      branch: "fizzy-99-something",
      project: "marketplace",
      agent: "Sherlock",
      source: "fizzy",
      source_data: { "card_internal_id" => "uuid-fizzy-99", "card_number" => 99 }
    )

    result = find_work_item_by_card("uuid-fizzy-99")
    refute_nil result
    _wid, info = result
    assert_equal "fizzy-99-something", info["branch"]
    assert_equal 99, info["sources"]["fizzy"]["card_number"]
  end

  def test_register_work_item_creates_new
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid = register_work_item(
      branch: "new-feature-branch",
      worktree: "/tmp/worktree",
      project: "marketplace",
      agent: "Galen",
      source: "discord",
      source_data: { "thread_id" => "12345" }
    )

    assert wid.start_with?("wi-")
    info = find_work_item_by_id(wid)
    assert_equal "new-feature-branch", info["branch"]
    assert_equal "/tmp/worktree", info["worktree"]
    assert_equal "12345", info["sources"]["discord"]["thread_id"]
  end

  def test_register_work_item_updates_existing_branch
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid1 = register_work_item(branch: "shared-branch", project: "brainiac", agent: "Galen",
                              source: "discord", source_data: { "thread_id" => "111" })

    # Register same branch from fizzy — should attach to existing work item
    wid2 = register_work_item(branch: "shared-branch", worktree: "/tmp/new-wt", agent: "Sherlock",
                              source: "fizzy", source_data: { "card_number" => 50 })

    assert_equal wid1, wid2
    info = find_work_item_by_id(wid1)
    assert_equal "/tmp/new-wt", info["worktree"]
    assert_equal "Sherlock", info["agent"]
    assert_equal "111", info["sources"]["discord"]["thread_id"]
    assert_equal 50, info["sources"]["fizzy"]["card_number"]
  end

  def test_register_work_item_source
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid = register_work_item(branch: "my-branch", project: "brainiac", agent: "Galen")

    success = register_work_item_source(work_item_id: wid, source: "github",
                                        source_data: { "prs" => [{ "number" => 8 }] })
    assert success
    info = find_work_item_by_id(wid)
    assert_equal [{ "number" => 8 }], info["sources"]["github"]["prs"]
  end

  def test_register_work_item_source_by_branch
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    register_work_item(branch: "branch-for-source", project: "brainiac", agent: "Galen")

    success = register_work_item_source(branch: "branch-for-source", source: "fizzy",
                                        source_data: { "card_number" => 77 })
    assert success
    result = find_work_item_by_branch("branch-for-source")
    assert_equal 77, result[1]["sources"]["fizzy"]["card_number"]
  end

  def test_register_work_item_source_not_found
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    refute register_work_item_source(work_item_id: "wi-nonexistent", source: "github", source_data: {})
  end

  def test_update_work_item_overrides_by_id
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid = register_work_item(branch: "override-branch", project: "brainiac", agent: "Galen")

    success = update_work_item_overrides(work_item_id: wid, cli_provider: "grok", model: "claude-opus-4.5")
    assert success
    info = find_work_item_by_id(wid)
    assert_equal "grok", info["overrides"]["cli_provider"]
    assert_equal "claude-opus-4.5", info["overrides"]["model"]
    assert_nil info["overrides"]["effort"]
  end

  def test_update_work_item_overrides_by_branch
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    register_work_item(branch: "override-branch-2", project: "brainiac", agent: "Galen")

    success = update_work_item_overrides(branch: "override-branch-2", effort: "high")
    assert success
    overrides = work_item_overrides_for(branch: "override-branch-2")
    assert_equal "high", overrides["effort"]
  end

  def test_update_work_item_overrides_merges_incrementally
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid = register_work_item(branch: "incremental-branch", project: "brainiac", agent: "Galen")

    update_work_item_overrides(work_item_id: wid, cli_provider: "grok")
    update_work_item_overrides(work_item_id: wid, effort: "high")

    overrides = work_item_overrides_for(work_item_id: wid)
    assert_equal "grok", overrides["cli_provider"]
    assert_equal "high", overrides["effort"]
  end

  def test_update_work_item_overrides_not_found
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    refute update_work_item_overrides(work_item_id: "wi-nonexistent", cli_provider: "grok")
  end

  def test_work_item_overrides_for_empty_when_none_set
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid = register_work_item(branch: "no-overrides", project: "brainiac", agent: "Galen")

    overrides = work_item_overrides_for(work_item_id: wid)
    assert_equal({}, overrides)
  end

  def test_work_item_overrides_for_not_found
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    assert_equal({}, work_item_overrides_for(work_item_id: "wi-nonexistent"))
  end

  def test_resolve_work_item_overrides_uses_stored_when_no_inline
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid = register_work_item(branch: "resolve-test", project: "brainiac", agent: "Galen")
    update_work_item_overrides(work_item_id: wid, cli_provider: "grok", effort: "high")

    resolved = resolve_work_item_overrides(work_item_id: wid)
    assert_equal "grok", resolved[:cli_provider]
    assert_equal "high", resolved[:effort]
    assert_nil resolved[:model]
  end

  def test_resolve_work_item_overrides_inline_wins_and_persists
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    wid = register_work_item(branch: "resolve-inline-test", project: "brainiac", agent: "Galen")
    update_work_item_overrides(work_item_id: wid, cli_provider: "grok")

    resolved = resolve_work_item_overrides(work_item_id: wid, inline_cli_provider: "kiro", inline_model: "claude-opus-4.5")
    assert_equal "kiro", resolved[:cli_provider]
    assert_equal "claude-opus-4.5", resolved[:model]

    # Verify it was persisted
    stored = work_item_overrides_for(work_item_id: wid)
    assert_equal "kiro", stored["cli_provider"]
    assert_equal "claude-opus-4.5", stored["model"]
  end

  def test_resolve_work_item_overrides_no_work_item
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    resolved = resolve_work_item_overrides(branch: "nonexistent", inline_cli_provider: "grok")
    assert_equal "grok", resolved[:cli_provider]
  end

  def with_profiles(profiles)
    original = PROFILES.dup
    PROFILES.replace(profiles)
    yield
  ensure
    PROFILES.replace(original)
  end

  def test_resolve_work_item_overrides_profile_sticks_until_changed
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    with_profiles("q" => { "env" => {}, "default" => true }, "k+" => { "env" => {} }) do
      wid = register_work_item(branch: "profile-sticky", project: "brainiac", agent: "Galen")

      assert_equal "k+", resolve_work_item_overrides(work_item_id: wid, inline_profile: "K+")[:profile]
      # Untagged follow-up keeps the stored profile
      assert_equal "k+", resolve_work_item_overrides(work_item_id: wid)[:profile]
      # Explicit switch replaces it
      assert_equal "q", resolve_work_item_overrides(work_item_id: wid, inline_profile: "q")[:profile]
      assert_equal "q", work_item_overrides_for(work_item_id: wid)["profile"]
    end
  end

  def test_resolve_work_item_overrides_does_not_persist_unknown_profile
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    with_profiles("k+" => { "env" => {} }) do
      wid = register_work_item(branch: "profile-typo", project: "brainiac", agent: "Galen")
      resolve_work_item_overrides(work_item_id: wid, inline_profile: "k+")

      assert_equal "kk", resolve_work_item_overrides(work_item_id: wid, inline_profile: "kk")[:profile]
      assert_equal "k+", work_item_overrides_for(work_item_id: wid)["profile"]
    end
  end

  def test_generate_work_item_id_deterministic_for_branch
    id1 = generate_work_item_id(branch: "my-feature")
    id2 = generate_work_item_id(branch: "my-feature")
    assert_equal id1, id2
    assert id1.start_with?("wi-")
  end

  def test_generate_work_item_id_different_branches
    id1 = generate_work_item_id(branch: "branch-a")
    id2 = generate_work_item_id(branch: "branch-b")
    refute_equal id1, id2
  end

  # --- load_cli_provider tests ---

  def test_load_cli_provider_with_profile_agent_flag
    provider_dir = File.join(TEST_BRAINIAC_DIR, "cli-providers")
    File.write(File.join(provider_dir, "codex.json"), JSON.generate({
                                                                      "binary" => "codex",
                                                                      "default_args" => "exec --sandbox workspace-write -",
                                                                      "agent_flag" => "--profile",
                                                                      "model_flag" => "--model",
                                                                      "prompt_mode" => "stdin",
                                                                      "models" => { "o3" => "o3", "o4-mini" => "o4-mini" }
                                                                    }))

    config = load_cli_provider("codex")
    assert_equal "codex", config["agent_cli"]
    assert_equal "--profile", config["agent_flag"]
    assert_equal "exec --sandbox workspace-write -", config["agent_cli_args"]
    assert_equal "--model", config["agent_model_flag"]
    assert_equal "stdin", config["prompt_mode"]
    assert_equal({ "o3" => "o3", "o4-mini" => "o4-mini" }, config["allowed_models"])
  end

  def test_load_cli_provider_with_null_agent_flag
    provider_dir = File.join(TEST_BRAINIAC_DIR, "cli-providers")
    File.write(File.join(provider_dir, "grok-test.json"), JSON.generate({
                                                                          "binary" => "grok",
                                                                          "default_args" => "--always-approve",
                                                                          "agent_flag" => nil,
                                                                          "model_flag" => "--model",
                                                                          "prompt_mode" => "flag",
                                                                          "prompt_flag" => "--prompt-file"
                                                                        }))

    config = load_cli_provider("grok-test")
    assert_equal "grok", config["agent_cli"]
    assert_nil config["agent_flag"]
    # nil agent_flag should be preserved (not compacted away)
    assert config.key?("agent_flag")
  end

  def test_load_cli_provider_missing_agent_flag_defaults_to_agent
    provider_dir = File.join(TEST_BRAINIAC_DIR, "cli-providers")
    File.write(File.join(provider_dir, "minimal.json"), JSON.generate({
                                                                        "binary" => "some-cli",
                                                                        "default_args" => ""
                                                                      }))

    config = load_cli_provider("minimal")
    assert_equal "--agent", config["agent_flag"]
  end

  # --- build_agent_cmd tests ---

  def test_build_agent_cmd_default_agent_flag
    resolved = {
      "agent_cli" => "kiro-cli",
      "agent_flag" => "--agent",
      "agent_cli_args" => "chat --no-interactive",
      "agent_model_flag" => "--model",
      "allowed_models" => { "opus" => "claude-opus-4.5" }
    }
    cmd = build_agent_cmd(resolved, agent_config_name: "sherlock", model: "claude-opus-4.5")
    assert_equal %w[kiro-cli --agent sherlock chat --no-interactive --model claude-opus-4.5], cmd
  end

  def test_build_agent_cmd_profile_agent_flag_for_codex
    resolved = {
      "agent_cli" => "codex",
      "agent_flag" => "--profile",
      "agent_cli_args" => "exec --sandbox workspace-write -",
      "agent_model_flag" => "--model",
      "allowed_models" => { "o3" => "o3", "o4-mini" => "o4-mini" },
      "prompt_mode" => "stdin"
    }
    cmd = build_agent_cmd(resolved, agent_config_name: "sherlock", model: "o3")
    assert_equal %w[codex --profile sherlock exec --sandbox workspace-write - --model o3], cmd
  end

  def test_build_agent_cmd_null_agent_flag_suppresses_agent_name
    resolved = {
      "agent_cli" => "grok",
      "agent_flag" => nil,
      "agent_cli_args" => "--always-approve",
      "agent_model_flag" => "--model",
      "allowed_models" => {}
    }
    cmd = build_agent_cmd(resolved, agent_config_name: "sherlock")
    assert_equal %w[grok --always-approve], cmd
    refute_includes cmd, "sherlock"
  end

  def test_build_agent_cmd_no_agent_config_name
    resolved = {
      "agent_cli" => "codex",
      "agent_flag" => "--profile",
      "agent_cli_args" => "exec -",
      "agent_model_flag" => "--model",
      "allowed_models" => {}
    }
    cmd = build_agent_cmd(resolved, agent_config_name: nil)
    assert_equal %w[codex exec -], cmd
    refute_includes cmd, "--profile"
  end

  def test_build_agent_cmd_prompt_flag_mode
    resolved = {
      "agent_cli" => "grok",
      "agent_flag" => nil,
      "agent_cli_args" => "--always-approve",
      "agent_model_flag" => "--model",
      "allowed_models" => {},
      "prompt_mode" => "flag",
      "prompt_flag" => "--prompt-file"
    }
    cmd = build_agent_cmd(resolved, prompt_file: "/tmp/prompt.md")
    assert_equal %w[grok --always-approve --prompt-file /tmp/prompt.md], cmd
  end

  def test_detect_model_from_inline_text
    config = PROJECTS["marketplace"]
    assert_equal "claude-opus-4.5", detect_model(config, text: "[opus] do the thing")
  end

  def test_detect_model_from_tags
    config = PROJECTS["marketplace"]
    assert_equal "claude-sonnet-4.6", detect_model(config, tags: [{ "name" => "sonnet" }])
  end

  def test_detect_model_text_priority_over_tags
    config = PROJECTS["marketplace"]
    result = detect_model(config, text: "[haiku] review", tags: [{ "name" => "opus" }])
    assert_equal "claude-haiku-4.5", result
  end

  def test_mark_and_check_card_merged
    mark_work_item_merged(100)
    assert work_item_merged?(100)
  end

  def test_card_not_merged_initially
    refute work_item_merged?(999)
  end

  def test_detect_cli_provider_from_text
    assert_equal "grok", detect_cli_provider(text: "[cli:grok] do stuff")
  end

  def test_default_project_key
    assert_equal "brainiac", default_project_key
  end

  def test_intent_skip_returns_false_when_no_message
    refute intent_skip?(nil, agent_name: "Sherlock")
  end

  def test_intent_skip_returns_false_when_no_agent_name
    refute intent_skip?("do the thing", agent_name: nil)
  end

  def test_intent_skip_returns_false_when_intent_disabled
    # Default config has intent disabled
    refute intent_skip?("do the thing", agent_name: "Sherlock", source: :discord)
  end

  def test_intent_skip_returns_false_when_enabled_but_connection_fails
    original = BRAINIAC_CONFIG.dup
    BRAINIAC_CONFIG["intent"] = { "enabled" => true, "endpoint" => "http://localhost:99999/api/generate", "timeout" => 1 }

    # check_intent fail-opens (returns true) → intent_skip? returns false (don't skip)
    refute intent_skip?("do the thing", agent_name: "Sherlock", source: :discord)
  ensure
    BRAINIAC_CONFIG.replace(original)
  end

  # --- prior_session_exists? tests ---

  def test_prior_session_exists_with_dotdir
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, ".grok"))
      assert prior_session_exists?(dir, "grok")
    end
  end

  def test_prior_session_exists_with_recent_log
    Dir.mktmpdir do |dir|
      tmp = File.join(dir, "tmp")
      FileUtils.mkdir_p(tmp)
      FileUtils.touch(File.join(tmp, "agent-test-20260824.log"))
      record_last_cli(dir, "somecli")
      assert prior_session_exists?(dir, "somecli")
    end
  end

  def test_prior_session_exists_ignores_recent_log_from_other_cli
    Dir.mktmpdir do |dir|
      tmp = File.join(dir, "tmp")
      FileUtils.mkdir_p(tmp)
      FileUtils.touch(File.join(tmp, "agent-test-20260824.log"))
      record_last_cli(dir, "/usr/bin/kiro-cli")
      refute prior_session_exists?(dir, "claude")
    end
  end

  def test_prior_session_exists_ignores_recent_log_without_marker
    Dir.mktmpdir do |dir|
      tmp = File.join(dir, "tmp")
      FileUtils.mkdir_p(tmp)
      FileUtils.touch(File.join(tmp, "agent-test-20260824.log"))
      refute prior_session_exists?(dir, "somecli")
    end
  end

  def test_cli_switched_since_last_run
    Dir.mktmpdir do |dir|
      refute cli_switched_since_last_run?(dir, "claude")
      record_last_cli(dir, "/usr/local/bin/kiro-cli")
      assert_equal "kiro-cli", last_cli_for(dir)
      assert cli_switched_since_last_run?(dir, "claude")
      refute cli_switched_since_last_run?(dir, "kiro-cli")
    end
  end

  def test_resolve_resume_starts_fresh_after_provider_switch
    Dir.mktmpdir do |dir|
      record_last_cli(dir, "kiro-cli")
      resolved = { "agent_cli" => "claude", "resume_id_flag" => "--resume" }
      refute resolve_resume(true, resolved, dir, session_id: "old-claude-session")
      record_last_cli(dir, "claude")
      assert_equal({ "flag" => "--resume", "id" => "old-claude-session" },
                   resolve_resume(true, resolved, dir, session_id: "old-claude-session"))
    end
  end

  def test_resume_viable_false_after_provider_switch
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, ".grok"))
      record_last_cli(dir, "kiro-cli")
      project_config = { "repo_path" => dir, "agent_cli" => "grok", "resume_flag" => "-c" }
      refute resume_viable?(project_config: project_config, chdir: dir)
      record_last_cli(dir, "grok")
      assert resume_viable?(project_config: project_config, chdir: dir)
    end
  end

  def test_prior_session_exists_with_stale_log
    Dir.mktmpdir do |dir|
      tmp = File.join(dir, "tmp")
      FileUtils.mkdir_p(tmp)
      log_file = File.join(tmp, "agent-test-20260820.log")
      FileUtils.touch(log_file, mtime: Time.now - 100_000)
      refute prior_session_exists?(dir, "somecli")
    end
  end

  def test_prior_session_exists_no_markers
    Dir.mktmpdir do |dir|
      refute prior_session_exists?(dir, "codex")
    end
  end

  def test_prior_session_exists_with_centralized_session_dir
    Dir.mktmpdir do |dir|
      target_cwd = File.join(dir, "project")
      FileUtils.mkdir_p(target_cwd)

      session_dir = File.join(dir, "sessions", "2026", "08", "24")
      FileUtils.mkdir_p(session_dir)

      # Write a session file with matching cwd
      session_data = { "timestamp" => "2026-08-24T12:00:00Z", "ordinal" => 0,
                       "type" => "session_meta",
                       "payload" => { "session_id" => "test-123", "cwd" => target_cwd } }
      File.write(File.join(session_dir, "session-test.jsonl"), JSON.generate(session_data))

      assert prior_session_exists?(target_cwd, "codex", session_dir: File.join(dir, "sessions"))
    end
  end

  def test_prior_session_exists_centralized_wrong_cwd
    Dir.mktmpdir do |dir|
      target_cwd = File.join(dir, "project")
      FileUtils.mkdir_p(target_cwd)

      session_dir = File.join(dir, "sessions", "2026", "08", "24")
      FileUtils.mkdir_p(session_dir)

      # Write a session file with a DIFFERENT cwd
      session_data = { "timestamp" => "2026-08-24T12:00:00Z", "ordinal" => 0,
                       "type" => "session_meta",
                       "payload" => { "session_id" => "test-456", "cwd" => "/some/other/path" } }
      File.write(File.join(session_dir, "session-other.jsonl"), JSON.generate(session_data))

      refute prior_session_exists?(target_cwd, "codex", session_dir: File.join(dir, "sessions"))
    end
  end

  def test_prior_session_exists_centralized_stale_session
    Dir.mktmpdir do |dir|
      target_cwd = File.join(dir, "project")
      FileUtils.mkdir_p(target_cwd)

      session_dir = File.join(dir, "sessions", "2026", "08", "20")
      FileUtils.mkdir_p(session_dir)

      session_data = { "timestamp" => "2026-08-20T12:00:00Z", "ordinal" => 0,
                       "type" => "session_meta",
                       "payload" => { "session_id" => "test-old", "cwd" => target_cwd } }
      session_file = File.join(session_dir, "session-old.jsonl")
      File.write(session_file, JSON.generate(session_data))
      FileUtils.touch(session_file, mtime: Time.now - 100_000)

      refute prior_session_exists?(target_cwd, "codex", session_dir: File.join(dir, "sessions"))
    end
  end

  # --- load_cli_provider tests ---

  def test_load_cli_provider_with_resume_args_and_session_dir
    provider_file = File.join(CLI_PROVIDERS_DIR, "test-codex.json")
    File.write(provider_file, JSON.generate({
                                              "binary" => "codex",
                                              "default_args" => "exec --dangerously-bypass-approvals-and-sandbox",
                                              "agent_flag" => nil,
                                              "model_flag" => "--model",
                                              "prompt_mode" => "stdin",
                                              "resume_flag" => nil,
                                              "resume_args" => "exec resume --last --dangerously-bypass-approvals-and-sandbox",
                                              "session_dir" => "~/.codex/sessions",
                                              "models" => { "o3" => "o3" }
                                            }))

    config = load_cli_provider("test-codex")
    assert_equal "codex", config["agent_cli"]
    assert_equal "exec resume --last --dangerously-bypass-approvals-and-sandbox", config["resume_args"]
    assert_equal "~/.codex/sessions", config["session_dir"]
    assert_nil config["resume_flag"]  # null in JSON should not be included
    assert_nil config["agent_flag"]   # explicitly null to suppress agent name
  ensure
    FileUtils.rm_f(provider_file)
  end

  def test_load_cli_provider_without_resume_args
    provider_file = File.join(CLI_PROVIDERS_DIR, "test-grok.json")
    File.write(provider_file, JSON.generate({
                                              "binary" => "grok",
                                              "default_args" => "--always-approve",
                                              "agent_flag" => nil,
                                              "model_flag" => "--model",
                                              "prompt_mode" => "flag",
                                              "prompt_flag" => "--prompt-file",
                                              "resume_flag" => "-c",
                                              "models" => { "build" => "grok-build" }
                                            }))

    config = load_cli_provider("test-grok")
    assert_equal "grok", config["agent_cli"]
    assert_equal "-c", config["resume_flag"]
    assert_nil config["resume_args"]
    assert_nil config["session_dir"]
  ensure
    FileUtils.rm_f(provider_file)
  end

  # --- build_agent_cmd tests ---

  def test_build_agent_cmd_basic
    resolved = {
      "agent_cli" => "kiro-cli",
      "agent_flag" => "--agent",
      "agent_cli_args" => "chat --no-interactive",
      "agent_model_flag" => "--model",
      "agent_effort_flag" => "--effort",
      "allowed_models" => { "opus" => "claude-opus-4.5" },
      "prompt_mode" => "stdin"
    }
    cmd = build_agent_cmd(resolved, agent_config_name: "sherlock", model: "claude-opus-4.5")
    assert_equal %w[kiro-cli --agent sherlock chat --no-interactive --model claude-opus-4.5], cmd
  end

  def test_build_agent_cmd_with_cwd_flag
    resolved = {
      "agent_cli" => "codex",
      "agent_flag" => nil,
      "agent_cli_args" => "--full-auto",
      "agent_model_flag" => "-m",
      "cwd_flag" => "-C",
      "allowed_models" => { "o4-mini" => "o4-mini" },
      "prompt_mode" => "flag",
      "prompt_flag" => "--prompt-file"
    }
    cmd = build_agent_cmd(resolved, model: "o4-mini", chdir: "/home/user/projects/myapp", prompt_file: "/tmp/prompt.md")
    assert_equal %w[codex -C /home/user/projects/myapp --full-auto -m o4-mini --prompt-file /tmp/prompt.md], cmd
  end

  def test_build_agent_cmd_cwd_flag_omitted_when_no_chdir
    resolved = {
      "agent_cli" => "codex",
      "agent_flag" => nil,
      "agent_cli_args" => "--full-auto",
      "cwd_flag" => "-C",
      "prompt_mode" => "stdin"
    }
    cmd = build_agent_cmd(resolved)
    assert_equal %w[codex --full-auto], cmd
    refute_includes cmd, "-C"
  end

  def test_build_agent_cmd_no_cwd_flag_in_config
    resolved = {
      "agent_cli" => "kiro-cli",
      "agent_flag" => "--agent",
      "agent_cli_args" => "chat --no-interactive",
      "prompt_mode" => "stdin"
    }
    cmd = build_agent_cmd(resolved, agent_config_name: "sherlock", chdir: "/home/user/project")
    # chdir is passed but no cwd_flag in config — should not appear in cmd
    assert_equal %w[kiro-cli --agent sherlock chat --no-interactive], cmd
    refute_includes cmd, "/home/user/project"
  end

  def test_build_agent_cmd_cwd_flag_position_before_args
    resolved = {
      "agent_cli" => "codex",
      "agent_flag" => nil,
      "agent_cli_args" => "--full-auto --sandbox workspace-write",
      "cwd_flag" => "-C",
      "prompt_mode" => "stdin"
    }
    cmd = build_agent_cmd(resolved, chdir: "/tmp/worktree")
    # -C should appear right after the binary, before default_args
    assert_equal "codex", cmd[0]
    assert_equal "-C", cmd[1]
    assert_equal "/tmp/worktree", cmd[2]
    assert_equal "--full-auto", cmd[3]
  end

  def test_build_agent_cmd_resume_flag
    resolved = {
      "agent_cli" => "grok",
      "agent_flag" => nil,
      "agent_cli_args" => "--always-approve",
      "resume_flag" => "-c",
      "prompt_mode" => "stdin"
    }
    cmd = build_agent_cmd(resolved, resume: "-c")
    assert_equal %w[grok --always-approve -c], cmd
  end

  def test_build_agent_cmd_resume_args_replaces_default_args
    resolved = {
      "agent_cli" => "codex",
      "agent_flag" => nil,
      "agent_cli_args" => "exec --dangerously-bypass-approvals-and-sandbox",
      "resume_args" => "exec resume --last --dangerously-bypass-approvals-and-sandbox"
    }
    cmd = build_agent_cmd(resolved, resume: :resume_args)
    assert_equal %w[codex exec resume --last --dangerously-bypass-approvals-and-sandbox], cmd
  end

  def test_build_agent_cmd_resume_args_with_model
    resolved = {
      "agent_cli" => "codex",
      "agent_flag" => nil,
      "agent_cli_args" => "exec --dangerously-bypass-approvals-and-sandbox",
      "resume_args" => "exec resume --last --dangerously-bypass-approvals-and-sandbox",
      "agent_model_flag" => "--model",
      "allowed_models" => { "o3" => "o3", "o4-mini" => "o4-mini" }
    }
    cmd = build_agent_cmd(resolved, model: "o4-mini", resume: :resume_args)
    assert_equal %w[codex exec resume --last --dangerously-bypass-approvals-and-sandbox --model o4-mini], cmd
  end

  def test_build_agent_cmd_no_resume_uses_default_args
    resolved = {
      "agent_cli" => "codex",
      "agent_flag" => nil,
      "agent_cli_args" => "exec --dangerously-bypass-approvals-and-sandbox",
      "resume_args" => "exec resume --last --dangerously-bypass-approvals-and-sandbox"
    }
    cmd = build_agent_cmd(resolved, resume: false)
    assert_equal %w[codex exec --dangerously-bypass-approvals-and-sandbox], cmd
  end

  def test_build_agent_cmd_with_standard_effort_flag
    resolved = {
      "agent_cli" => "kiro-cli",
      "agent_cli_args" => "chat --no-interactive",
      "agent_flag" => "--agent",
      "agent_effort_flag" => "--effort",
      "agent_model_flag" => "--model",
      "allowed_models" => { "opus" => "claude-opus-4.5" }
    }
    cmd = build_agent_cmd(resolved, agent_config_name: "sherlock", effort: "high")
    assert_includes cmd, "--effort"
    assert_includes cmd, "high"
    idx = cmd.index("--effort")
    assert_equal "high", cmd[idx + 1]
  end

  def test_build_agent_cmd_with_config_override_effort
    resolved = {
      "agent_cli" => "codex",
      "agent_cli_args" => "--full-auto",
      "agent_flag" => nil,
      "effort_config_key" => "model_reasoning_effort",
      "config_override_flag" => "-c",
      "agent_model_flag" => "--model",
      "allowed_models" => { "gpt5" => "gpt-5.5" }
    }
    cmd = build_agent_cmd(resolved, effort: "high")
    assert_includes cmd, "-c"
    idx = cmd.index("-c")
    assert_equal 'model_reasoning_effort="high"', cmd[idx + 1]
    # Should NOT include --effort
    refute_includes cmd, "--effort"
  end

  def test_build_agent_cmd_with_effort_map
    resolved = {
      "agent_cli" => "codex",
      "agent_cli_args" => "--full-auto",
      "agent_flag" => nil,
      "effort_config_key" => "model_reasoning_effort",
      "config_override_flag" => "-c",
      "effort_map" => { "max" => "xhigh", "low" => "low" },
      "agent_model_flag" => "--model",
      "allowed_models" => {}
    }
    cmd = build_agent_cmd(resolved, effort: "max")
    idx = cmd.index("-c")
    assert_equal 'model_reasoning_effort="xhigh"', cmd[idx + 1]
  end

  def test_build_agent_cmd_effort_map_passthrough_unmapped
    resolved = {
      "agent_cli" => "codex",
      "agent_cli_args" => "--full-auto",
      "agent_flag" => nil,
      "effort_config_key" => "model_reasoning_effort",
      "config_override_flag" => "-c",
      "effort_map" => { "max" => "xhigh" },
      "agent_model_flag" => "--model",
      "allowed_models" => {}
    }
    # "medium" isn't in the map, so it passes through unchanged
    cmd = build_agent_cmd(resolved, effort: "medium")
    idx = cmd.index("-c")
    assert_equal 'model_reasoning_effort="medium"', cmd[idx + 1]
  end

  def test_build_agent_cmd_no_effort_when_nil
    resolved = {
      "agent_cli" => "codex",
      "agent_cli_args" => "--full-auto",
      "agent_flag" => nil,
      "effort_config_key" => "model_reasoning_effort",
      "config_override_flag" => "-c",
      "agent_effort_flag" => "--effort",
      "agent_model_flag" => "--model",
      "allowed_models" => {}
    }
    cmd = build_agent_cmd(resolved, effort: nil)
    refute_includes cmd, "-c"
    refute_includes cmd, "--effort"
  end

  def test_build_agent_cmd_config_override_defaults_to_dash_c
    # If config_override_flag is not set, defaults to "-c"
    resolved = {
      "agent_cli" => "codex",
      "agent_cli_args" => "--full-auto",
      "agent_flag" => nil,
      "effort_config_key" => "model_reasoning_effort",
      "agent_model_flag" => "--model",
      "allowed_models" => {}
    }
    cmd = build_agent_cmd(resolved, effort: "high")
    assert_includes cmd, "-c"
    idx = cmd.index("-c")
    assert_equal 'model_reasoning_effort="high"', cmd[idx + 1]
  end

  # --- resume_viable? tests ---

  def test_resume_viable_with_resume_args_and_matching_session
    Dir.mktmpdir do |dir|
      target_cwd = File.join(dir, "project")
      FileUtils.mkdir_p(target_cwd)

      session_dir = File.join(dir, "sessions", "2026", "08", "24")
      FileUtils.mkdir_p(session_dir)
      session_data = { "payload" => { "cwd" => target_cwd } }
      File.write(File.join(session_dir, "session.jsonl"), JSON.generate(session_data))

      provider_file = File.join(CLI_PROVIDERS_DIR, "test-resume-viable.json")
      File.write(provider_file, JSON.generate({
                                                "binary" => "codex",
                                                "default_args" => "exec --bypass",
                                                "agent_flag" => nil,
                                                "resume_args" => "exec resume --last --bypass",
                                                "session_dir" => File.join(dir, "sessions")
                                              }))

      project_config = { "cli_provider" => "test-resume-viable", "repo_path" => target_cwd }
      assert resume_viable?(project_config: project_config, chdir: target_cwd)
    ensure
      FileUtils.rm_f(provider_file)
    end
  end

  def test_resume_viable_false_when_no_resume_support
    project_config = { "repo_path" => "/tmp" }
    refute resume_viable?(project_config: project_config, chdir: "/tmp")
  end

  def test_resume_viable_false_when_no_matching_session
    Dir.mktmpdir do |dir|
      target_cwd = File.join(dir, "project")
      FileUtils.mkdir_p(target_cwd)

      # Empty sessions dir — no matching sessions
      session_dir = File.join(dir, "sessions")
      FileUtils.mkdir_p(session_dir)

      provider_file = File.join(CLI_PROVIDERS_DIR, "test-resume-viable2.json")
      File.write(provider_file, JSON.generate({
                                                "binary" => "codex",
                                                "default_args" => "exec --bypass",
                                                "agent_flag" => nil,
                                                "resume_args" => "exec resume --last --bypass",
                                                "session_dir" => session_dir
                                              }))

      project_config = { "cli_provider" => "test-resume-viable2", "repo_path" => target_cwd }
      refute resume_viable?(project_config: project_config, chdir: target_cwd)
    ensure
      FileUtils.rm_f(provider_file)
    end
  end

  # --- resolve_resume tests ---

  def test_resolve_resume_returns_false_when_not_requested
    resolved = { "resume_flag" => "--resume", "agent_cli" => "kiro-cli" }
    refute resolve_resume(false, resolved, "/tmp")
  end

  def test_resolve_resume_returns_false_when_no_flag_or_args
    resolved = { "agent_cli" => "codex" }
    refute resolve_resume(true, resolved, "/tmp")
  end

  def test_resolve_resume_returns_resume_args_symbol
    Dir.mktmpdir do |dir|
      target_cwd = File.join(dir, "project")
      FileUtils.mkdir_p(target_cwd)

      session_dir = File.join(dir, "sessions", "2026", "08", "24")
      FileUtils.mkdir_p(session_dir)
      session_data = { "payload" => { "cwd" => target_cwd } }
      File.write(File.join(session_dir, "session.jsonl"), JSON.generate(session_data))

      resolved = {
        "agent_cli" => "codex",
        "resume_args" => "exec resume --last --dangerously-bypass-approvals-and-sandbox",
        "session_dir" => File.join(dir, "sessions")
      }
      result = resolve_resume(true, resolved, target_cwd)
      assert_equal :resume_args, result
    end
  end

  def test_resolve_resume_returns_flag_string
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, ".grok"))
      resolved = {
        "agent_cli" => "grok",
        "resume_flag" => "-c"
      }
      result = resolve_resume(true, resolved, dir)
      assert_equal "-c", result
    end
  end

  # --- map_effort_level tests ---

  def test_map_effort_level_with_map
    resolved = { "effort_map" => { "max" => "xhigh", "low" => "minimal" } }
    assert_equal "xhigh", map_effort_level("max", resolved)
    assert_equal "minimal", map_effort_level("low", resolved)
    assert_equal "medium", map_effort_level("medium", resolved) # passthrough
  end

  def test_map_effort_level_without_map
    resolved = {}
    assert_equal "high", map_effort_level("high", resolved)
  end

  def test_map_effort_level_nil_effort
    resolved = { "effort_map" => { "max" => "xhigh" } }
    assert_nil map_effort_level(nil, resolved)
  end

  # --- load_cli_provider tests (cwd/effort) ---

  def test_load_cli_provider_with_cwd_flag
    provider_file = File.join(TEST_BRAINIAC_DIR, "cli-providers", "codex-test.json")
    File.write(provider_file, JSON.generate({
                                              "binary" => "codex",
                                              "default_args" => "--full-auto",
                                              "agent_flag" => nil,
                                              "model_flag" => "-m",
                                              "cwd_flag" => "-C",
                                              "prompt_mode" => "flag",
                                              "prompt_flag" => "--prompt-file",
                                              "models" => { "o4-mini" => "o4-mini" }
                                            }))
    config = load_cli_provider("codex-test")
    assert_equal "-C", config["cwd_flag"]
    assert_equal "codex", config["agent_cli"]
    assert_nil config["agent_flag"]
  ensure
    FileUtils.rm_f(provider_file)
  end

  def test_load_cli_provider_with_effort_config_key
    # Write a codex-like provider config to the test cli-providers dir
    provider_file = File.join(TEST_BRAINIAC_DIR, "cli-providers", "codex-effort-test.json")
    File.write(provider_file, JSON.generate({
                                              "binary" => "codex",
                                              "default_args" => "--full-auto",
                                              "agent_flag" => nil,
                                              "model_flag" => "--model",
                                              "effort_flag" => nil,
                                              "effort_config_key" => "model_reasoning_effort",
                                              "config_override_flag" => "-c",
                                              "effort_map" => { "max" => "xhigh", "low" => "low" },
                                              "prompt_mode" => "stdin",
                                              "models" => { "gpt5" => "gpt-5.5" },
                                              "efforts" => %w[low medium high xhigh max]
                                            }))
    config = load_cli_provider("codex-effort-test")
    assert_equal "codex", config["agent_cli"]
    assert_equal "model_reasoning_effort", config["effort_config_key"]
    assert_equal "-c", config["config_override_flag"]
    assert_equal({ "max" => "xhigh", "low" => "low" }, config["effort_map"])
    assert_nil config["agent_effort_flag"] # effort_flag was nil, so it's compacted out
  ensure
    FileUtils.rm_f(provider_file)
  end

  def test_load_cli_provider_without_cwd_flag
    provider_file = File.join(TEST_BRAINIAC_DIR, "cli-providers", "kiro-test.json")
    File.write(provider_file, JSON.generate({
                                              "binary" => "kiro-cli",
                                              "default_args" => "chat --no-interactive",
                                              "model_flag" => "--model",
                                              "models" => { "opus" => "claude-opus-4.5" }
                                            }))
    config = load_cli_provider("kiro-test")
    refute config.key?("cwd_flag")
    assert_equal "kiro-cli", config["agent_cli"]
  ensure
    FileUtils.rm_f(provider_file)
  end

  def test_full_integration_codex_effort_via_provider
    # Write a codex-like provider config
    provider_file = File.join(TEST_BRAINIAC_DIR, "cli-providers", "codex-int.json")
    File.write(provider_file, JSON.generate({
                                              "binary" => "codex",
                                              "default_args" => "--full-auto",
                                              "agent_flag" => nil,
                                              "model_flag" => "--model",
                                              "effort_flag" => nil,
                                              "effort_config_key" => "model_reasoning_effort",
                                              "config_override_flag" => "-c",
                                              "effort_map" => { "max" => "xhigh" },
                                              "prompt_mode" => "stdin",
                                              "models" => { "gpt5" => "gpt-5.5" },
                                              "efforts" => %w[low medium high xhigh max]
                                            }))
    # Resolve through the full pipeline
    project_config = { "cli_provider" => "codex-int" }
    resolved = resolve_project_cli_config(project_config)
    cmd = build_agent_cmd(resolved, effort: "max")
    # Should produce: codex --full-auto -c 'model_reasoning_effort="xhigh"'
    assert_equal "codex", cmd[0]
    assert_includes cmd, "-c"
    idx = cmd.index("-c")
    assert_equal 'model_reasoning_effort="xhigh"', cmd[idx + 1]
    refute_includes cmd, "--effort"
  ensure
    FileUtils.rm_f(provider_file)
  end

  # --- OpenCode-style session id resume ---

  def test_load_cli_provider_resume_id_fields
    provider_file = File.join(TEST_BRAINIAC_DIR, "cli-providers", "opencode-sess.json")
    File.write(provider_file, JSON.generate({
                                              "binary" => "opencode",
                                              "default_args" => "run --auto",
                                              "agent_flag" => nil,
                                              "resume_id_flag" => "--session",
                                              "session_list_command" => "opencode session list --format json",
                                              "title_flag" => "--title",
                                              "models" => { "auto" => "ollama/qwen3.6:latest" }
                                            }))
    config = load_cli_provider("opencode-sess")
    assert_equal "--session", config["resume_id_flag"]
    assert_equal "opencode session list --format json", config["session_list_command"]
    assert_equal "--title", config["title_flag"]
  ensure
    FileUtils.rm_f(provider_file)
  end

  def test_find_work_item_by_worktree
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    Dir.mktmpdir do |dir|
      worktree = File.join(dir, "wt")
      FileUtils.mkdir_p(worktree)
      wid = register_work_item(branch: "sess-branch", worktree: worktree, project: "brainiac", agent: "Galen")
      found_id, info = find_work_item_by_worktree(worktree)
      assert_equal wid, found_id
      assert_equal worktree, info["worktree"]
    end
  end

  def test_update_and_read_cli_session
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    Dir.mktmpdir do |dir|
      worktree = File.join(dir, "wt")
      FileUtils.mkdir_p(worktree)
      wid = register_work_item(branch: "sess-store", worktree: worktree, project: "brainiac", agent: "Galen")
      assert update_work_item_cli_session(agent_cli: "opencode", session_id: "ses_abc", worktree: worktree)
      assert_equal "ses_abc", cli_session_id_for(agent_cli: "/usr/bin/opencode", work_item_id: wid)
      assert_equal "ses_abc", find_work_item_by_id(wid).dig("cli_sessions", "opencode")
    end
  end

  def test_parse_session_list_output_strips_mise_prefix
    raw = <<~OUTPUT
      mise ~/.config/mise/config.toml tools: opencode@1.18.30
      [
        {"id": "ses_new", "directory": "/tmp/a", "updated": 20},
        {"id": "ses_old", "directory": "/tmp/a", "updated": 10}
      ]
    OUTPUT
    sessions = parse_session_list_output(raw)
    assert_equal 2, sessions.size
    assert_equal "ses_new", sessions[0]["id"]
    assert_equal "/tmp/a", sessions[0]["directory"]
  end

  def test_parse_session_list_output_kiro_envelopes
    raw = <<~JSON
      [{"cwd":"/tmp/card-wt","sessions":[
        {"sessionId":"old-id","updatedAt":"2026-09-01T00:00:00.000Z"},
        {"sessionId":"new-id","updatedAt":"2026-09-10T00:00:00.000Z"}
      ],"complete":true}]
    JSON
    sessions = parse_session_list_output(raw)
    assert_equal 2, sessions.size
    assert_equal "old-id", sessions[0]["id"]
    assert_equal "/tmp/card-wt", sessions[0]["directory"]
    assert_equal "new-id", sessions[1]["id"]
    assert_equal "new-id", select_session_id_for_directory(sessions, "/tmp/card-wt")
  end

  def test_select_session_id_for_directory_picks_newest
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "a"))
      FileUtils.mkdir_p(File.join(dir, "b"))
      sessions = [
        { "id" => "ses_old", "directory" => File.join(dir, "a"), "updated" => 10 },
        { "id" => "ses_new", "directory" => File.join(dir, "a"), "updated" => 20 },
        { "id" => "ses_other", "directory" => File.join(dir, "b"), "updated" => 99 }
      ]
      assert_equal "ses_new", select_session_id_for_directory(sessions, File.join(dir, "a"))
    end
  end

  def test_build_agent_cmd_mints_new_session_id
    resolved = {
      "agent_cli" => "grok",
      "agent_flag" => nil,
      "agent_cli_args" => "--always-approve",
      "new_session_id_flag" => "--session-id",
      "resume_id_flag" => "--resume"
    }
    cmd = build_agent_cmd(resolved, new_session_id: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
    assert_equal %w[grok --always-approve --session-id aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee], cmd
  end

  def test_build_agent_cmd_resume_skips_minted_id
    resolved = {
      "agent_cli" => "grok",
      "agent_flag" => nil,
      "agent_cli_args" => "--always-approve",
      "new_session_id_flag" => "--session-id",
      "resume_id_flag" => "--resume"
    }
    cmd = build_agent_cmd(resolved, resume: { "flag" => "--resume", "id" => "existing-id" },
                                    new_session_id: "should-not-appear")
    assert_equal %w[grok --always-approve --resume existing-id], cmd
  end

  def test_mint_cli_session_id_whenever_starting_fresh
    resolved = { "new_session_id_flag" => "--session-id" }
    id = mint_cli_session_id(resolved, resuming: false)
    assert_match(/\A[0-9a-f-]{36}\z/, id)
    refute_equal id, mint_cli_session_id(resolved, resuming: false)
    assert_nil mint_cli_session_id(resolved, resuming: { "flag" => "--resume", "id" => id })
    assert_nil mint_cli_session_id({}, resuming: false)
  end

  def test_build_agent_cmd_with_session_id_resume
    resolved = {
      "agent_cli" => "opencode",
      "agent_flag" => nil,
      "agent_cli_args" => "run --auto",
      "agent_model_flag" => "--model",
      "allowed_models" => { "auto" => "ollama/qwen3.6:latest" },
      "title_flag" => "--title",
      "resume_id_flag" => "--session"
    }
    cmd = build_agent_cmd(resolved, model: "auto", resume: { "flag" => "--session", "id" => "ses_abc" },
                                    title: "wi-123")
    assert_equal %w[opencode run --auto --model ollama/qwen3.6:latest --title wi-123 --session ses_abc], cmd
  end

  def test_resolve_resume_returns_session_id_hash
    resolved = { "agent_cli" => "opencode", "resume_id_flag" => "--session" }
    result = resolve_resume(true, resolved, "/tmp", session_id: "ses_abc")
    assert_equal({ "flag" => "--session", "id" => "ses_abc" }, result)
  end

  def test_resolve_resume_id_flag_without_stored_id
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    resolved = { "agent_cli" => "opencode", "resume_id_flag" => "--session" }
    refute resolve_resume(true, resolved, "/tmp/no-work-item")
  end

  def test_resume_viable_with_stored_session_id
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    Dir.mktmpdir do |dir|
      worktree = File.join(dir, "wt")
      FileUtils.mkdir_p(worktree)
      register_work_item(branch: "sess-viable", worktree: worktree, project: "brainiac", agent: "Galen")
      update_work_item_cli_session(agent_cli: "opencode", session_id: "ses_live", worktree: worktree)

      provider_file = File.join(CLI_PROVIDERS_DIR, "opencode-viable.json")
      File.write(provider_file, JSON.generate({
                                                "binary" => "opencode",
                                                "default_args" => "run --auto",
                                                "agent_flag" => nil,
                                                "resume_id_flag" => "--session"
                                              }))
      project_config = { "cli_provider" => "opencode-viable", "repo_path" => worktree }
      assert resume_viable?(project_config: project_config, chdir: worktree)
    ensure
      FileUtils.rm_f(provider_file)
    end
  end

  def test_select_session_id_for_directory_never_borrows_another_directory
    sessions = [{ "id" => "ses_elsewhere", "directory" => "/tmp/some-other-dir", "updated" => 99 }]
    assert_nil select_session_id_for_directory(sessions, "/tmp/card-wt")
  end

  # A fake kiro: lists the sessions of the account in KIRO_HOME for the directory it runs in.
  def write_fake_session_lister(dir)
    script = File.join(dir, "list-sessions")
    File.write(script, <<~SH)
      #!/bin/sh
      id=$(cat "$KIRO_HOME/session-id" 2>/dev/null)
      if [ -n "$id" ]; then
        printf '[{"cwd":"%s","sessions":[{"sessionId":"%s","updatedAt":"2026-12-22T14:46:42Z"}]}]' "$(pwd -P)" "$id"
      else
        printf '[{"cwd":"%s","sessions":[]}]' "$(pwd -P)"
      fi
    SH
    FileUtils.chmod(0o755, script)
    script
  end

  def with_profile_accounts
    FileUtils.rm_f(WORK_ITEM_MAP_FILE)
    saved = PROFILES.dup
    Dir.mktmpdir do |dir|
      worktree = File.join(dir, "wt")
      default_home = File.join(dir, "default-home")
      other_home = File.join(dir, "other-home")
      [worktree, default_home, other_home].each { |d| FileUtils.mkdir_p(d) }
      PROFILES.replace("main" => { "env" => { "KIRO_HOME" => default_home }, "default" => true },
                       "other" => { "env" => { "KIRO_HOME" => other_home } })
      resolved = { "agent_cli" => "kiro-cli", "resume_id_flag" => "--resume-id",
                   "session_list_command" => write_fake_session_lister(dir),
                   "session_id_field" => "sessionId", "session_directory_field" => "cwd",
                   "session_updated_field" => "updatedAt" }
      register_work_item(branch: "profile-sessions", worktree: worktree, project: "brainiac", agent: "Galen")
      yield worktree, default_home, other_home, resolved
    end
  ensure
    PROFILES.replace(saved)
  end

  def test_capture_cli_session_id_lists_under_the_run_env_and_directory
    with_profile_accounts do |worktree, default_home, other_home, resolved|
      File.write(File.join(default_home, "session-id"), "sess_default_account")
      File.write(File.join(other_home, "session-id"), "sess_other_account")

      capture_cli_session_id(resolved: resolved, chdir: worktree, env: { "KIRO_HOME" => other_home })

      assert_equal "sess_other_account", cli_session_id_for(agent_cli: "kiro-cli", worktree: worktree)
    end
  end

  def test_stored_session_is_not_viable_in_another_profiles_account
    with_profile_accounts do |worktree, _default_home, other_home, resolved|
      File.write(File.join(other_home, "session-id"), "sess_other_account")
      update_work_item_cli_session(agent_cli: "kiro-cli", session_id: "sess_other_account", worktree: worktree)

      refute stored_cli_session_viable?(resolved, worktree, env: session_lookup_env("Galen", nil, worktree))
      assert stored_cli_session_viable?(resolved, worktree, env: session_lookup_env("Galen", "other", worktree))

      update_work_item_overrides(branch: "profile-sessions", profile: "other")
      assert stored_cli_session_viable?(resolved, worktree, env: session_lookup_env("Galen", nil, worktree))
    end
  end

  def test_fill_subagent_prompt_renders_provider_tool_and_tiers
    resolved = { "subagents" => { "tool" => "Agent", "models" => { "research" => "haiku" },
                                  "usage" => ["Pass `model` to pick the tier."] } }
    prompt = fill_subagent_prompt("before\n{{SUBAGENTS}}\nafter", resolved, model: "fable")

    assert_includes prompt, "You have the `Agent` tool"
    assert_includes prompt, "You (fable) are the orchestrator"
    assert_includes prompt, "- research: `haiku`"
    assert_includes prompt, "- Pass `model` to pick the tier."
    refute_includes prompt, "use_subagent"
    refute_includes prompt, "{{SUBAGENTS}}"
  end

  def test_fill_subagent_prompt_drops_section_without_provider_block
    prompt = fill_subagent_prompt("before\n{{SUBAGENTS}}\nafter", {})

    assert_equal "before\nafter", prompt
  end

  def test_load_cli_provider_keeps_subagents_block
    provider_file = File.join(CLI_PROVIDERS_DIR, "test-subagents.json")
    FileUtils.mkdir_p(CLI_PROVIDERS_DIR)
    File.write(provider_file, JSON.generate("binary" => "x", "subagents" => { "tool" => "Agent" }))

    assert_equal({ "tool" => "Agent" }, load_cli_provider("test-subagents")["subagents"])
  ensure
    FileUtils.rm_f(provider_file)
  end
end
