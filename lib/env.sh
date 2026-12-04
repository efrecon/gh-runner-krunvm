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

# Read the env file at $1, made of KEY=VALUE lines. Blank lines, comments and an
# optional leading "export" are allowed. Values can be single- or double-quoted,
# unquoted values end at a whitespace-preceded #. Values are never evaluated.
# Lines with an unterminated quote are ignored, text after a closing quote too.
# $2 is a space-separated list of names to skip, e.g. those already in the
# environment. $3 is a space-separated list of names to set without exporting
# them, e.g. secrets. Only names starting with one of the prefixes in $4... are
# set, and exported so child processes inherit them.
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

    trace "%s:%d: Setting %s" "$_el_file" "$_el_lineno" "$_el_name"
    if glob_match "$_el_private" "* $_el_name *"; then
      # Never exported, not even for a moment: the commands run while
      # loading, e.g. to log, would inherit it.
      unset "$_el_name"
      # shellcheck disable=SC2229 # reads into the variable named by $_el_name
      IFS= read -r "$_el_name" <<EOF || true
$_el_value
EOF
    else
      export "$_el_name=$_el_value"
    fi
  done < "$_el_file"
  unset _el_file _el_skip _el_private _el_cr _el_lineno _el_line _el_name _el_known _el_pfx _el_value _el_quote _el_rest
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

# Print the space-separated names of set variables starting with one of the
# prefixes in $1...
env_names() {
  _en_re=$(printf '%s|' "$@")
  set | grep_lenient -oE "^(${_en_re%|})[A-Za-z0-9_]*=" | tr -d = | tr '\n' ' '
  unset _en_re
}

# Check and load the env files named in the space-separated list $2 from each
# directory of the colon-separated list $1, in order. $3, $4 and $5... are the
# skip list, the private names and the prefixes, as for env_load.
env_search() {
  _es_path=$1; _es_names=$2; _es_skip=$3; _es_private=$4
  shift 4

  # Remember the current state of filename expansion (glob) option.
  if glob_match "$-" '*f*'; then
    _es_glob=-f
  else
    _es_glob=+f
  fi
  set -f

  # Split on colons and spaces only: directory and file names are never globbed.
  _es_ifs=$IFS; IFS=:
  for _es_dir in $_es_path; do
    IFS=$_es_ifs
    [ -n "$_es_dir" ] && [ -d "$_es_dir" ] || continue
    for _es_name in $_es_names; do
      _es_file=${_es_dir%/}/$_es_name
      [ -f "$_es_file" ] || continue
      verbose "Reading env file: $_es_file"
      # shellcheck disable=SC2086 # private names are a space-separated list
      env_check "$_es_file" $_es_private
      env_load "$_es_file" "$_es_skip" "$_es_private" "$@"
    done
  done

  # Restore field splitting and glob option.
  IFS=$_es_ifs
  set "$_es_glob"
  unset _es_path _es_names _es_skip _es_private _es_glob _es_ifs _es_dir _es_name _es_file
}

# Keep the variables named $1... set, but stop exporting them, so the commands
# run from here do not inherit them. Only single-line values are kept whole.
unexport() {
  for _ue_name; do
    # printenv only sees exported variables, i.e. the ones to change.
    _ue_value=$(printenv "$_ue_name") || continue
    unset "$_ue_name"
    # shellcheck disable=SC2229 # reads into the variable named by $_ue_name
    IFS= read -r "$_ue_name" <<EOF || true
$_ue_value
EOF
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
