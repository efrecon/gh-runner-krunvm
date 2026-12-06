#!/bin/sh

# Read, load and hide environment variables: env files, secrets kept away from
# child processes. Needs lib/common.sh for logging.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi


# Get the value of a variable in an env file. The function enforces sourcing in
# a separate process to avoid leaking out the sources variables.
get_env() (
  # Only accept valid variable names, since the name is passed to eval.
  if glob_match "${2:-}" '' '[0-9]*' '*[!A-Za-z0-9_]*'; then
    return 1
  fi
  if [ "$#" -ge 2 ]; then
    if [ -f "$1" ]; then
      # shellcheck disable=SC1090 # We want to source the file. Danger zone!
      . "$1"

      eval printf %s "\"\$$2\"" || true
    fi
  fi
)

# Set the variable named $1, a valid name, to $2. When $3 is 1, the variable is
# set without being exported, not even for a moment: the commands run meanwhile,
# e.g. to log, would inherit it. Otherwise, it is exported. Values can span
# several lines.
_env_set() {
  if [ "$3" = 1 ]; then
    unset "$1"
    eval "$1=\$2"
  else
    export "$1=$2"
  fi
}

# Read the env file at $1, made of KEY=VALUE lines. Blank lines, comments and an
# optional leading "export" are allowed. Values can be single- or double-quoted,
# unquoted values end at a whitespace-preceded #. Values are never evaluated.
# Lines with an unterminated quote are ignored, text after a closing quote too.
# $2 is a space-separated list of names to skip, e.g. those already in the
# environment. $3 is a space-separated list of names to set without exporting
# them, e.g. secrets. Only names starting with one of the prefixes in $4... are
# set, and exported so child processes inherit them. A NAME_FILE=PATH line sets
# NAME to the content of the file at PATH, trailing newlines removed, e.g. to
# read Docker secrets. A relative PATH is relative to the directory of the env
# file. The skip list, private names and prefixes apply to NAME.
# shellcheck disable=SC2094 # $1 is only mentioned in logs, never written to
env_load() {
  _el_file=$1
  _el_skip=" $2 "
  _el_private=" $3 "
  shift 3
  _el_cr=$(printf '\r')
  _el_lineno=0
  while IFS= read -r _el_line || [ -n "$_el_line" ]; do
    _el_lineno=$((_el_lineno + 1))
    # Remove DOS line endings and leading whitespace.
    _el_line=${_el_line%"$_el_cr"}
    _el_line=${_el_line#"${_el_line%%[![:space:]]*}"}
    case "$_el_line" in
      ""|"#"*) continue;;
      export[[:space:]]*)
        _el_line=${_el_line#export}
        _el_line=${_el_line#"${_el_line%%[![:space:]]*}"}
        ;;
    esac
    if ! glob_match "$_el_line" '*=*'; then
      warn "%s:%d: Not a KEY=VALUE line, ignored" "$_el_file" "$_el_lineno"
      continue
    fi

    _el_name=${_el_line%%=*}
    _el_name=${_el_name%"${_el_name##*[![:space:]]}"}
    if glob_match "$_el_name" '' '[0-9]*' '*[!A-Za-z0-9_]*'; then
      warn "%s:%d: Invalid variable name %s, ignored" "$_el_file" "$_el_lineno" "$_el_name"
      continue
    fi
    # NAME_FILE sets NAME, from the content of a file.
    _el_from=$_el_name
    if glob_match "$_el_name" '?*_FILE'; then
      _el_name=${_el_name%_FILE}
    fi
    # Prefixes are variable names as well, so they hold no glob characters.
    _el_known=0
    for _el_pfx; do
      if glob_match "$_el_name" "${_el_pfx}*"; then
        _el_known=1
        break
      fi
    done
    if [ "$_el_known" = 0 ]; then
      warn "%s:%d: %s does not start with any of: %s, ignored" "$_el_file" "$_el_lineno" "$_el_name" "$*"
      continue
    fi
    if glob_match "$_el_skip" "* $_el_name *"; then
      trace "%s:%d: %s cannot be set from this file, ignored" "$_el_file" "$_el_lineno" "$_el_name"
      continue
    fi

    _el_value=${_el_line#*=}
    _el_value=${_el_value#"${_el_value%%[![:space:]]*}"}
    if glob_match "$_el_value" '"*' "'*"; then
      _el_quote=${_el_value%"${_el_value#?}"}
      _el_value=${_el_value#?}
      # The quote is " or ', never a glob character.
      if ! glob_match "$_el_value" "*${_el_quote}*"; then
        warn "%s:%d: Unterminated quote in the value of %s, ignored" "$_el_file" "$_el_lineno" "$_el_name"
        continue
      fi
      _el_rest=${_el_value#*"$_el_quote"}
      _el_rest=${_el_rest#"${_el_rest%%[![:space:]]*}"}
      if ! glob_match "$_el_rest" '' '#*'; then
        warn "%s:%d: Text after the closing quote of %s, ignored" "$_el_file" "$_el_lineno" "$_el_name"
      fi
      _el_value=${_el_value%%"$_el_quote"*}
    else
      # Strip comments before trimming, as "KEY= # comment" is an empty value.
      _el_value=${_el_line#*=}
      _el_value=${_el_value%%[[:space:]]#*}
      _el_value=${_el_value#"${_el_value%%[![:space:]]*}"}
      _el_value=${_el_value%"${_el_value##*[![:space:]]}"}
    fi

    if [ "$_el_from" != "$_el_name" ]; then
      _el_path=$_el_value
      if ! glob_match "$_el_path" '/*'; then
        _el_path=$(dirname -- "$_el_file")/$_el_path
      fi
      if ! _el_value=$(_env_read_file "$_el_path"); then
        warn "%s:%d: Cannot read %s from %s, ignored" "$_el_file" "$_el_lineno" "$_el_from" "$_el_path"
        continue
      fi
      if glob_match "$_el_private" "* $_el_name *"; then
        env_check_secret "$_el_path" "$_el_name"
      fi
      trace "%s:%d: Setting %s from the file in %s" "$_el_file" "$_el_lineno" "$_el_name" "$_el_from"
    else
      trace "%s:%d: Setting %s" "$_el_file" "$_el_lineno" "$_el_name"
    fi
    if glob_match "$_el_private" "* $_el_name *"; then
      _env_set "$_el_name" "$_el_value" 1
    else
      _env_set "$_el_name" "$_el_value" 0
    fi
  done < "$_el_file"
  unset _el_file _el_skip _el_private _el_cr _el_lineno _el_line _el_name _el_from _el_path _el_known _el_pfx _el_value _el_quote _el_rest
}

# Print the content of the file at $1, without its trailing newlines. Fail when
# it cannot be read, e.g. it is missing or a directory.
_env_read_file() {
  [ -f "$1" ] && [ -r "$1" ] || return 1
  cat -- "$1"
}

# For each set variable called NAME_FILE, where NAME starts with one of the
# prefixes in $2..., set NAME to the content of the file at the path held by
# NAME_FILE, trailing newlines removed, then unset NAME_FILE. This is for Docker
# secrets, e.g. RUNNER_PAT_FILE=/run/secrets/pat. Names in the space-separated
# list $1 are set without being exported, e.g. secrets, others are exported. A
# NAME already set wins over NAME_FILE, which is then ignored.
env_from_files() {
  _ef_private=" $1 "
  shift
  for _ef_from in $(env_names "$@"); do
    glob_match "$_ef_from" '?*_FILE' || continue
    _ef_name=${_ef_from%_FILE}
    # Leave alone e.g. RUNNER_FILE, which would set RUNNER, out of the prefixes.
    _ef_known=0
    for _ef_pfx; do
      if glob_match "$_ef_name" "${_ef_pfx}*"; then
        _ef_known=1
        break
      fi
    done
    [ "$_ef_known" = 1 ] || continue
    # Names from env_names are valid: safe to eval.
    _ef_path=
    eval "_ef_path=\${$_ef_from}"
    unset "$_ef_from"
    if eval "[ -n \"\${$_ef_name+x}\" ]"; then
      warn "Both %s and %s are set, %s ignored" "$_ef_name" "$_ef_from" "$_ef_from"
      continue
    fi
    if ! _ef_value=$(_env_read_file "$_ef_path"); then
      warn "Cannot read %s from %s, ignored" "$_ef_from" "$_ef_path"
      continue
    fi
    if glob_match "$_ef_private" "* $_ef_name *"; then
      env_check_secret "$_ef_path" "$_ef_name"
    fi
    trace "Setting %s from the file in %s" "$_ef_name" "$_ef_from"
    if glob_match "$_ef_private" "* $_ef_name *"; then
      _env_set "$_ef_name" "$_ef_value" 1
    else
      _env_set "$_ef_name" "$_ef_value" 0
    fi
  done
  unset _ef_private _ef_from _ef_name _ef_known _ef_pfx _ef_path _ef_value
}

# Warn when other users could change the env file at $1: it is not owned by us
# or root, or is group- or world-writable. Also warn when it is group- or
# world-readable and sets one of the secret variables named in $2...
env_check() {
  _ec_file=$1
  shift
  # ls output is POSIX, stat options are not. -L checks what is actually read.
  read -r _ec_mode _ec_links _ec_uid _ec_rest <<EOF
$(ls -lnL -- "$_ec_file")
EOF
  _ec_me=$(id -u)
  if [ "$_ec_uid" != "$_ec_me" ] && [ "$_ec_uid" != 0 ]; then
    warn "%s is owned by uid %s, neither you (%s) nor root" "$_ec_file" "$_ec_uid" "$_ec_me"
  fi
  if glob_match "$_ec_mode" '?????w*' '????????w*'; then
    warn "%s can be changed by other users, chmod go-w" "$_ec_file"
  fi
  if glob_match "$_ec_mode" '????r*' '???????r*'; then
    for _ec_name; do
      if grep -qE "^[[:space:]]*(export[[:space:]]+)?${_ec_name}[[:space:]]*=" "$_ec_file"; then
        warn "%s sets %s and can be read by other users, chmod 600" "$_ec_file" "$_ec_name"
      fi
    done
  fi
  unset _ec_file _ec_mode _ec_links _ec_uid _ec_rest _ec_me _ec_name
}

# Warn when other users can read or change the file at $1, which holds the
# secret variable $2, e.g. through RUNNER_PAT_FILE. Its owner is not checked:
# Docker secrets are bind mounts, owned by a user of the host.
env_check_secret() {
  # ls output is POSIX, stat options are not. -L checks what is actually read.
  read -r _ecs_mode _ecs_rest <<EOF
$(ls -lnL -- "$1")
EOF
  # Drop the type and the permissions of the owner, keep those of the others.
  if glob_match "${_ecs_mode#????}" '*[rw]*'; then
    warn "%s holds %s and can be read or changed by other users, chmod 600" "$1" "$2"
  fi
  unset _ecs_mode _ecs_rest
}

# Print the space-separated names of set variables starting with one of the
# prefixes in $1..., each once.
env_names() {
  _en_re=$(printf '%s|' "$@")
  # Some shells, e.g. dash, print multi-line values as is: a line of a value can
  # look like an assignment, so keep only the names that are set.
  for _en_name in $(set | grep_lenient -oE "^(${_en_re%|})[A-Za-z0-9_]*=" | tr -d = | LC_ALL=C sort -u); do
    if eval "[ -n \"\${$_en_name+x}\" ]"; then
      printf '%s ' "$_en_name"
    fi
  done
  unset _en_re _en_name
}

# Print the variable named $1, a valid name, as an assignment that sh can
# source. The value is single-quoted, so it can span several lines.
env_assign() {
  _ea_value=
  eval "_ea_value=\${$1-}"
  printf "%s='%s'\n" "$1" "$(printf %s "$_ea_value" | sed "s/'/'\\\\''/g")"
  unset _ea_value
}

# Print the paths of the files named in the space-separated list $2 found in
# the directories of the colon-separated list $1, one per line, in the order to
# read them: by directory, then by name. Names can hold a /, e.g. sub/my.env.
env_find() {
  # Remember the current state of filename expansion (glob) option.
  if glob_match "$-" '*f*'; then
    _efi_glob=-f
  else
    _efi_glob=+f
  fi
  set -f

  # Split on colons and spaces only: directory and file names are never globbed.
  _efi_ifs=$IFS; IFS=:
  for _efi_dir in $1; do
    IFS=$_efi_ifs
    [ -n "$_efi_dir" ] && [ -d "$_efi_dir" ] || continue
    for _efi_name in $2; do
      _efi_file=${_efi_dir%/}/$_efi_name
      if [ -f "$_efi_file" ]; then printf %s\\n "$_efi_file"; fi
    done
  done

  # Restore field splitting and glob option.
  IFS=$_efi_ifs
  set "$_efi_glob"
  unset _efi_glob _efi_ifs _efi_dir _efi_name _efi_file
}

# Check and load the env files named in the space-separated list $2 from each
# directory of the colon-separated list $1, in order. $3, $4 and $5... are the
# skip list, the private names and the prefixes, as for env_load.
env_search() {
  _es_files=$(env_find "$1" "$2")
  _es_skip=$3; _es_private=$4
  shift 4
  while IFS= read -r _es_file; do
    [ -n "$_es_file" ] || continue
    verbose "Reading env file: $_es_file"
    # shellcheck disable=SC2086 # private names are a space-separated list
    env_check "$_es_file" $_es_private
    env_load "$_es_file" "$_es_skip" "$_es_private" "$@"
  done <<EOF
$_es_files
EOF
  unset _es_files _es_skip _es_private _es_file
}

# Keep the variables named $1..., valid names, set, but stop exporting them, so
# the commands run from here do not inherit them. Trailing newlines are removed.
unexport() {
  for _ue_name; do
    # printenv only sees exported variables, i.e. the ones to change.
    _ue_value=$(printenv "$_ue_name") || continue
    _env_set "$_ue_name" "$_ue_value" 1
  done
  unset _ue_name _ue_value
}

# Replace the shell with the command after --, exporting the variables named
# before it. Call it in the background or a subshell, so the caller keeps them
# unexported and, in the background, $! is the PID of the command.
exec_exported() {
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    # shellcheck disable=SC2163 # exports the variable named by $1
    export "$1"
    shift
  done
  shift
  exec "$@"
}
