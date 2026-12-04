#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
TOKEN_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${TOKEN_VERBOSE:=0}"

# Where to send logs
: "${TOKEN_LOG:=2}"

# GitHub host, e.g. github.com or github.example.com
: "${TOKEN_GITHUB:="github.com"}"

# Version of the GitHub API to use
: "${TOKEN_API_VERSION:="v3"}"

# PAT to acquire the runner token with
: "${TOKEN_PAT:=""}"

# Scope of the runner, one of: repo, org or enterprise
: "${TOKEN_SCOPE:="repo"}"

# Name of organisation, enterprise or repo to attach the runner to, when
# relevant scope.
: "${TOKEN_PRINCIPAL:=""}"

# Kind of token to request: registration, to register runners, or remove, to
# unregister them. Both expire after one hour.
: "${TOKEN_KIND:="registration"}"

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$TOKEN_ROOTDIR/../lib/$module.sh"
done

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Acquire a runner token from GitHub API"

while getopts ":g:k:l:p:s:T:vh" opt; do
  case "$opt" in
    g) # GitHub host
      TOKEN_GITHUB="$OPTARG";;
    k) # Kind of token, registration (default) or remove
      TOKEN_KIND="$OPTARG";;
    l) # Where to send logs
      TOKEN_LOG="$OPTARG";;
    p) # Principal to authorise the runner for, name of repo, org or enterprise
      TOKEN_PRINCIPAL="$OPTARG";;
    s) # Scope of the token, one of repo, org or enterprise
      TOKEN_SCOPE="$OPTARG";;
    T) # Authorization token at the GitHub API
      TOKEN_PAT="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      TOKEN_VERBOSE=$((TOKEN_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "TOKEN";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_LOG=$TOKEN_LOG KRUNVM_RUNNER_VERBOSE=$TOKEN_VERBOSE

if [ -z "$TOKEN_PRINCIPAL" ]; then
  error "Principal must be set to name of repo, org or enterprise"
fi
check_command jq

# Set the API URL based on the GitHub host
if [ "$TOKEN_GITHUB" = "github.com" ]; then
  TOKEN_APIURL="https://api.${TOKEN_GITHUB}"
else
  TOKEN_APIURL="https://${TOKEN_GITHUB}/api/${TOKEN_API_VERSION}"
fi

# Construct the URL to request the token from
case "$TOKEN_SCOPE" in
  org*)
    TOKEN_URL="${TOKEN_APIURL}/orgs";;
  ent*)
    TOKEN_URL="${TOKEN_APIURL}/enterprises";;
  rep*)
    TOKEN_URL="${TOKEN_APIURL}/repos";;
  *)
    error "Invalid scope, must be one of repo, org or enterprise";;
esac
case "$TOKEN_KIND" in
  reg*)
    TOKEN_URL=${TOKEN_URL}/${TOKEN_PRINCIPAL}/actions/runners/registration-token;;
  rem*)
    TOKEN_URL=${TOKEN_URL}/${TOKEN_PRINCIPAL}/actions/runners/remove-token;;
  *)
    error "Invalid kind of token, must be one of registration or remove";;
esac

verbose "Requesting runner $TOKEN_KIND token from ${TOKEN_URL}"
curl \
  -fsSL \
  -XPOST \
  -H "Content-Length: 0" \
  -H "Authorization: token ${TOKEN_PAT}" \
  -H "Accept: application/vnd.github.${TOKEN_API_VERSION}+json" \
  "$TOKEN_URL" |
  # Fail, rather than print null, when the answer has no token.
  jq -er '.token // empty'
