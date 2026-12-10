# frozen_string_literal: true

# Generic notification system for Brainiac.
#
# Provides a channel-agnostic way to send messages. Plugins register as
# notification providers for their channel. Core code emits notifications
# without knowing which plugin will deliver them.
#
# Configuration in ~/.brainiac/brainiac.json:
#   "notifications": {
#     "deploy": { "channel": "discord", "target": "channel-id-123" },
#     "cron": { "channel": "discord", "target": "channel-id-456" },
#     "restart": { "channel": "discord", "target": "channel-id-789" },
#     "report": { "channel": "discord", "target": "channel-id-012" }
#   }
#
# Plugins register handlers:
#   Brainiac.on(:notify) do |ctx|
#     if ctx[:channel].to_s == "discord"
#       send_to_discord(ctx[:target], ctx[:message], agent: ctx[:agent])
#     end
#   end

NOTIFICATIONS_CONFIG_KEY = "notifications"

# Send a notification via the configured channel.
#
# @param event [Symbol, String] The notification event type (e.g. :deploy, :restart, :cron)
# @param message [String] The message content
# @param target [String, nil] Override target (channel ID, card number, etc.)
# @param channel [Symbol, String, nil] Override channel (:discord, :fizzy, etc.)
# @param agent [String, nil] Which agent identity to send as
# @param metadata [Hash] Extra context passed to the handler
def send_notification(event, message, target: nil, channel: nil, agent: nil, **metadata)
  config = notification_config_for(event)

  # Explicit params override config
  channel = (channel || config["channel"])&.to_sym
  target ||= config["target"]

  unless channel && target
    LOG.debug "[Notify] No channel/target configured for '#{event}', skipping" if LOG.debug?
    return false
  end

  agent ||= config["agent"]

  results = Brainiac.emit(:notify,
                          event: event.to_sym, channel: channel, target: target,
                          message: message, agent: agent, **metadata)

  if results.any?
    LOG.info "[Notify] #{event} delivered via #{channel} to #{target}"
    true
  else
    LOG.warn "[Notify] No handler responded for channel '#{channel}' (is the plugin installed?)"
    false
  end
rescue StandardError => e
  LOG.error "[Notify] Failed to send '#{event}': #{e.message}"
  false
end

# Get the notification config for a specific event type.
# Falls back to "default" config if no event-specific config exists.
def notification_config_for(event)
  brainiac_config_file = File.join(BRAINIAC_DIR, "brainiac.json")
  return {} unless File.exist?(brainiac_config_file)

  config = JSON.parse(File.read(brainiac_config_file))
  notifications = config[NOTIFICATIONS_CONFIG_KEY] || {}

  notifications[event.to_s] || notifications["default"] || {}
rescue JSON::ParserError
  {}
end

# Convenience: send a notification for cron job output.
def notify_cron_output(job, message, agent_name: nil)
  send_notification(:cron, message,
                    target: job[:notify_target],
                    channel: job[:notify_channel],
                    agent: agent_name || job[:agent],
                    job_id: job[:id],
                    forum_title: job[:forum_title],
                    forum_reply_to_latest: job[:forum_reply_to_latest])
end

# Convenience: send a deploy notification.
def notify_deploy(project_key, message)
  send_notification(:deploy, message, metadata_project: project_key)
end

# Convenience: send a restart notification.
def notify_restart(message)
  send_notification(:restart, message)
end

# --- Environment reports from agents (`brainiac report`) ---
#
# Sessions run unattended, so an agent that hits a broken environment (expired token,
# missing binary, a tool that fails on launch) has nobody to tell. `brainiac report`
# gives it a one-way channel: every report is appended to a log file, and the first
# report of a given problem is sent to the "report" notification target (falling back
# to "default"). Repeats within ENVIRONMENT_REPORT_INTERVAL are logged but not re-sent,
# because several sessions usually trip over the same problem.

ENVIRONMENT_REPORT_INTERVAL = 86_400
ENVIRONMENT_REPORT_MAX_LENGTH = 1000
ENVIRONMENT_REPORTS = { mutex: Mutex.new, sent: {} }.freeze
# The reply is fixed so the agent knows no answer is coming and keeps working.
ENVIRONMENT_REPORT_REPLY = "Recorded. Nobody will answer during this run, so carry on with what you can still do."

def environment_report_log_file
  File.join(BRAINIAC_DIR, "environment-reports.jsonl")
end

# Record a report and notify once per distinct problem. Returns a hash with
# :recorded, :duplicate and :notified.
def record_environment_report(message, agent: nil, session: nil, cwd: nil, now: Time.now)
  text = message.to_s.gsub(/\s+/, " ").strip[0, ENVIRONMENT_REPORT_MAX_LENGTH].to_s
  return { recorded: false, duplicate: false, notified: false } if text.empty?

  duplicate = environment_report_duplicate?(text, now.to_i)
  notified = !duplicate && send_notification(:report, environment_report_notice(text, agent: agent, session: session, cwd: cwd))
  append_environment_report(at: now.iso8601, agent: agent, session: session, cwd: cwd, message: text,
                            duplicate: duplicate, notified: notified)
  LOG.warn "[Report] #{agent || "unknown agent"}: #{text}#{" (repeat, not re-sent)" if duplicate}"
  { recorded: true, duplicate: duplicate, notified: notified }
end

# True when the same problem was already reported inside the interval. Digits are ignored
# so the same failure with a different pid, port or timestamp counts as one problem.
def environment_report_duplicate?(text, now)
  key = text.downcase.gsub(/\d+/, "#")
  ENVIRONMENT_REPORTS[:mutex].synchronize do
    last = ENVIRONMENT_REPORTS[:sent][key]
    next true if last && now - last < ENVIRONMENT_REPORT_INTERVAL

    ENVIRONMENT_REPORTS[:sent][key] = now
    false
  end
end

# The text comes from an agent and is posted by a bot. A zero-width space after each "@"
# keeps it from mentioning anyone, since a mention of another agent would dispatch it.
def environment_report_notice(text, agent: nil, session: nil, cwd: nil)
  origin = [agent || "An agent", session && "(#{session})"].compact.join(" ")
  notice = "🛠️ **Environment report** from #{origin}\n#{text}"
  notice += "\nWorking directory: `#{cwd}`" if cwd
  notice.gsub("@", "@​")
end

def append_environment_report(entry)
  File.open(environment_report_log_file, "a") { |f| f.puts(JSON.generate(entry)) }
rescue StandardError => e
  LOG.error "[Report] Could not write #{environment_report_log_file}: #{e.message}"
end
