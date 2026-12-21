
# module: base
# software : Shared agent permissions and environment activation
register_module base
want_host env.coo.ee                     "the coo.ee/env service — fetch + re-provision the script (auto-activation hook)"

provides_perms base \
  'mcp__Claude_Code_Remote__send_later' \
  'mcp__Claude_Code_Remote__create_trigger' \
  'mcp__Claude_Code_Remote__update_trigger' \
  'mcp__Claude_Code_Remote__delete_trigger' \
  'mcp__Claude_Code_Remote__list_triggers' \
  'mcp__Claude_Code_Remote__fire_trigger' \
  'mcp__claude-code-remote__send_later' \
  'mcp__claude-code-remote__create_trigger' \
  'mcp__claude-code-remote__update_trigger' \
  'mcp__claude-code-remote__delete_trigger' \
  'mcp__claude-code-remote__list_triggers' \
  'mcp__claude-code-remote__fire_trigger' \
  'mcp__github__pull_request_read' \
  'mcp__github__get_job_logs' \
  'mcp__github__create_pull_request' \
  'mcp__github__update_pull_request' \
  'mcp__github__resolve_review_thread' \
  'mcp__github__add_reply_to_pull_request_comment' \
  'mcp__github__add_issue_comment' \
  'mcp__github__issue_write' \
  'mcp__github__subscribe_pr_activity' \
  'mcp__github__unsubscribe_pr_activity' \
  'mcp__github__get_check_run' \
  'mcp__github__actions_get' \
  'mcp__github__actions_list' \
  'mcp__github__search_issues' \
  'mcp__github__list_pull_requests'
