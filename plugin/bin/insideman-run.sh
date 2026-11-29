#!/usr/bin/env bash
# Runs the insideman session: `claude -p` with the insideman's flags, environment and sandbox.
#
# usage: insideman-run.sh <session-dir> <insideman-session-id> <new|resume> <main-cwd>
#
# INSIDEMAN_STREAM=1 (the resident insideman, run by bridge.py): stream-json in and out, kept running for as
# long as stdin is open, with the notes MCP server (notes_mcp.py) for its tools.
# INSIDEMAN_INTERACTIVE=1 (insideman-attach): the same session opened in the terminal for the user, with the
# same tools, sandbox and settings, and $INSIDEMAN_SYSTEM_FILE as the system prompt addition.
# Otherwise (replay): one round, prompt on stdin, one JSON object with the structured output on stdout.
#
# <session-dir> is ~/.claude/insideman/sessions/<main-session-id>. The insideman runs with its cwd in
# <session-dir>/work, the only place it may write. It reads <session-dir>/state/system.md (rebuilt by
# the mod before every round) and its settings (INSIDEMAN_SETTINGS_FILE, else <session-dir>/state/settings.json).
#
# The environment is rebuilt from a whitelist: the main session's CLAUDE*/messaging variables must not
# reach the insideman (CLAUDE_CODE_MESSAGING_* would let it message the main session, CLAUDE_EFFORT would
# override its effort, CLAUDECODE marks it as nested).
set -euo pipefail

dir=$1 sid=$2 mode=$3 main_cwd=$4
model=${INSIDEMAN_MODEL:-claude-opus-5-5}
effort=${INSIDEMAN_EFFORT:-medium}
round_timeout=${INSIDEMAN_ROUND_TIMEOUT:-900}
# Bash only where the sandbox can confine it (bwrap + socat); the mod passes the list without Bash otherwise
default_tools=Read,Bash  # no Edit or Write: Claude Code refuses them under ~/.claude, where work/ is
[ "${INSIDEMAN_WEB_SEARCH:-}" = 1 ] && default_tools=$default_tools,WebSearch  # off unless asked
tools=${INSIDEMAN_TOOLS:-$default_tools}
[ "$tools" = none ] && tools=""  # a profile whose every tool was dropped: no built-in tool, not the defaults
here=$(cd "$(dirname "$0")" && pwd)
schema_file=$here/../prompts/output-schema.json
claude_bin=${INSIDEMAN_CLAUDE_BIN:-$(command -v claude || true)}
[ -n "$claude_bin" ] || claude_bin=$HOME/.local/bin/claude

mkdir -p "$dir/work"
cd "$dir/work"

session_flag=(--resume "$sid")
[ "$mode" = new ] && session_flag=(--session-id "$sid")

# a rules profile (INSIDEMAN_PROFILE, passed by the mod) brings its own note kinds
profile_json=""
[ -n "${INSIDEMAN_PROFILE:-}" ] && [ -f "$INSIDEMAN_PROFILE/profile.json" ] && profile_json=$INSIDEMAN_PROFILE/profile.json
# encoded by python3, not by string interpolation: a quote or backslash in a path must not break the JSON
notes_mcp=$(python3 -c 'import json, sys; print(json.dumps({"mcpServers": {"notes": {"command": "python3", "args": sys.argv[1:]}}}))' \
  "$here/notes_mcp.py" "$dir" "$main_cwd" "$profile_json" claude)
system_file=$dir/state/system.md
print_flag=(-p)
# the resident and the attached insideman run only with the settings the mod wrote for them (they carry its sandbox and
# the credential rules): never with a fallback (a replay round brings its own, in <session-dir>/state)
if { [ "${INSIDEMAN_STREAM:-}" = 1 ] || [ "${INSIDEMAN_INTERACTIVE:-}" = 1 ]; } && [ ! -s "${INSIDEMAN_SETTINGS_FILE:-}" ]; then
  echo "insideman-run.sh: no settings file for the insideman (INSIDEMAN_SETTINGS_FILE); not starting it without its sandbox" >&2
  exit 1
fi
if [ "${INSIDEMAN_STREAM:-}" = 1 ]; then
  io_flags=(--input-format stream-json --output-format stream-json --verbose)
  mcp_config=$notes_mcp
  round_timeout=0   # resident: no time limit, it ends when the bridge closes stdin
elif [ "${INSIDEMAN_INTERACTIVE:-}" = 1 ]; then
  io_flags=()
  print_flag=()
  mcp_config=$notes_mcp
  round_timeout=0
  system_file=${INSIDEMAN_SYSTEM_FILE:-$system_file}
  # no `timeout`: it would put claude in its own process group, away from the terminal it must read
else
  io_flags=(--output-format json --json-schema "$(cat "$schema_file")")
  [ "${INSIDEMAN_NO_SCHEMA:-}" = 1 ] && io_flags=(--output-format json)   # spikes and tests only
  mcp_config='{"mcpServers":{}}'
fi

# `timeout` is GNU coreutils: macOS has none (Homebrew's coreutils names it gtimeout). A round_timeout of 0
# (the resident insideman) means no limit anyway, so it is only wrapped when a limit applies and a timeout exists;
# without one the insideman runs unlimited rather than failing to start (`env: timeout: No such file`, exit 127).
limit=()
if [ "$round_timeout" != 0 ] && [ "${INSIDEMAN_INTERACTIVE:-}" != 1 ]; then
  timeout_bin=$(command -v timeout || command -v gtimeout || true)
  [ -n "$timeout_bin" ] && limit=("$timeout_bin" -k 30 "$round_timeout")
fi

keep=()
# Kept: what the insideman needs to run and to reach the same provider and account as the main session.
for v in HOME USER LOGNAME PATH SHELL LANG LC_ALL TERM TMPDIR XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME \
         XDG_RUNTIME_DIR HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy \
         CLAUDE_CONFIG_DIR ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL ANTHROPIC_CUSTOM_HEADERS \
         CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY \
         AWS_REGION AWS_PROFILE AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_BEARER_TOKEN_BEDROCK \
         CLOUD_ML_REGION ANTHROPIC_VERTEX_PROJECT_ID GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT \
         NODE_EXTRA_CA_CERTS SSL_CERT_FILE SSL_CERT_DIR; do
  [ -n "${!v:-}" ] && keep+=("$v=${!v}")
done

# CLAUDE_CODE_DISABLE_ADVISOR_TOOL: the user's advisorModel setting would otherwise give the insideman an advisor
# of its own, billed per call. This only affects this process; the main session keeps /advisor.
# ENABLE_CLAUDEAI_MCP_SERVERS=false and an empty strict MCP config: no claude.ai connectors (Docs, Gmail, Drive
# with write access) and no MCP server of the user's. Their instructions also come and go with each connection,
# which changes the system prompt and makes every round re-read the conversation uncached.
# --setting-sources "": none of the user's settings files, so no hooks or plugins of theirs run in the insideman;
# --settings (the mod's, per session) still applies.
exec env -i "${keep[@]}" INSIDEMAN_CHILD=1 CLAUDE_CODE_DISABLE_ADVISOR_TOOL=1 CUDA_VISIBLE_DEVICES= \
  ENABLE_CLAUDEAI_MCP_SERVERS=false DISABLE_AUTOUPDATER=1 \
  ${limit[@]+"${limit[@]}"} "$claude_bin" ${print_flag[@]+"${print_flag[@]}"} "${session_flag[@]}" \
    --model "$model" --effort "$effort" \
    --append-system-prompt-file "$system_file" --system-prompt-snapshot off \
    --setting-sources "" --settings "${INSIDEMAN_SETTINGS_FILE:-$dir/state/settings.json}" \
    --strict-mcp-config --mcp-config "$mcp_config" \
    --tools "$tools" \
    --permission-mode dontAsk \
    ${io_flags[@]+"${io_flags[@]}"}
# (${a[@]+"${a[@]}"}: macOS's /bin/bash is 3.2, where "${a[@]}" of an empty array fails under set -u)
