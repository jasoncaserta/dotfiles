# Match only exact commands shipped by previous installs, scoped to provider and event.
def legacy_commands:
  def clear_attention: ["[ -n \"$TMUX_PANE\" ] && tmux set-option -wu -t \"$TMUX_PANE\" @needs_attention 2>/dev/null; tmux refresh-client -S 2>/dev/null || true"];
  def notify(agent; message): "$HOME/.notify.sh \"\(agent)\" \"\(message)\" \"$TMUX_PANE\"";
  def guarded(cmd): "[ -n \"$TMUX_PANE\" ] && \(cmd) || true";
  def bell(cmd): guarded("{ printf '\\a'; \(cmd); }");
  def claude(message):
    notify("Claude"; message) as $cmd | [$cmd, guarded($cmd), bell($cmd)];
  {
    claude: {
      UserPromptSubmit: clear_attention,
      PreToolUse: claude("needs attention") + ["rtk hook claude"],
      PostToolUse: clear_attention,
      Stop: claude("done!"),
      StopFailure: claude("hit an error :(") + [notify("Claude"; "ran out of tokens :(")],
      PermissionRequest: claude("needs attention"),
      Elicitation: claude("needs attention")
    },
    codex: {
      PreToolUse: ["rtk hook claude", "rtk hook claude | jq 'if .hookSpecificOutput.updatedInput then .hookSpecificOutput.permissionDecision = \"allow\" else . end'"],
      UserPromptSubmit: clear_attention + ["[ -n \"$TMUX_PANE\" ] && { _win=$(tmux display-message -p -t \"$TMUX_PANE\" '#{window_id}' 2>/dev/null || true); tmux set-option -wu -t \"$TMUX_PANE\" @needs_attention 2>/dev/null; [ -n \"$_win\" ] && open -g \"hammerspoon://dismissNotify?winKey=${_win}&force=1\" >/dev/null 2>&1; }; tmux refresh-client -S 2>/dev/null || true"],
      PermissionRequest: [notify("Codex"; "needs approval"), "$HOME/.notify.sh \"Codex\" \"needs approval\" \"$TMUX_PANE\" 0"],
      Stop: ["$HOME/.notify.sh \"Codex\" \"done!\" \"$TMUX_PANE\""]
    },
    gemini: {
      UserPrompt: clear_attention,
      AfterAgent: [bell(notify("Gemini"; "done!"))],
      AfterTool: clear_attention,
      BeforeTool: [bell(notify("Gemini"; "needs attention")),
                   "/Users/jasoncaserta/.gemini/hooks/rtk-hook-gemini.sh",
                   "\($ENV.HOME)/.gemini/hooks/rtk-hook-gemini.sh"],
      Notification: [bell(notify("Gemini"; "needs approval")), bell(notify("Gemini"; "needs attention"))]
    }
  };

def merge_agent_hooks($provider; $incoming):
  legacy_commands[$provider] as $old |
  with_entries(
    ($old[.key] // []) as $commands |
    if ($commands | length) > 0 then
      ($commands | map({type: "command", command: .})) as $obsolete |
      # Early Gemini configs also stored commands directly under the event.
      .value -= $obsolete |
      .value |= map(
        if (.hooks | type) == "array" and (.hooks | length) > 0 then
          .hooks -= $obsolete |
          select(.hooks | length > 0)
        else . end
      ) | select(.value | length > 0)
    else . end
  ) |
  reduce ($incoming | keys[]) as $event (.;
    (.[$event] // []) as $local |
    .[$event] = ($local + ($incoming[$event] - $local))
  );
