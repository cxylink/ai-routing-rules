#!/usr/bin/env bash
# check-ai-exit.sh - Probe current outbound IP, region, and reachability for major AI services.
# Zero extra dependencies beyond curl and standard POSIX utilities.

set -u

PROXY=""
TIMEOUT=8
DISABLE_COLOR=0
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

usage() {
  cat <<'EOF'
Usage: check-ai-exit.sh [options]

Options:
  -x, --proxy <URL>     Optional HTTP/SOCKS5 proxy URL (e.g. http://127.0.0.1:7890)
  -t, --timeout <SEC>   Per-request timeout in seconds (default: 8)
      --no-color        Disable ANSI color output
  -h, --help            Show this help message and exit
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    -x|--proxy)
      if [ "$#" -lt 2 ]; then
        echo "Error: missing value for $1" >&2
        exit 2
      fi
      PROXY="$2"
      shift 2
      ;;
    -t|--timeout)
      if [ "$#" -lt 2 ]; then
        echo "Error: missing value for $1" >&2
        exit 2
      fi
      TIMEOUT="$2"
      shift 2
      ;;
    --no-color)
      DISABLE_COLOR=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown argument '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "$TIMEOUT" in
  ''|*[!0-9]*|0)
    echo "Error: --timeout must be a positive integer." >&2
    exit 2
    ;;
esac

if ! command -v curl >/dev/null 2>&1; then
  echo "Error: curl is required but not found in PATH." >&2
  exit 1
fi

if [ "$DISABLE_COLOR" -eq 0 ] && [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RESET=$(printf '\033[0m')
  C_BOLD=$(printf '\033[1m')
  C_GREEN=$(printf '\033[32m')
  C_YELLOW=$(printf '\033[33m')
  C_RED=$(printf '\033[31m')
  C_CYAN=$(printf '\033[36m')
else
  C_RESET=""
  C_BOLD=""
  C_GREEN=""
  C_YELLOW=""
  C_RED=""
  C_CYAN=""
fi

TMP_DIR=$(mktemp -d 2>/dev/null || mktemp -d -t ai-exit)
trap 'rm -rf "$TMP_DIR"' EXIT

RESP_HDR="$TMP_DIR/headers.txt"
RESP_BODY="$TMP_DIR/body.txt"

CURL_BASE=(-sS --http1.1 --connect-timeout "$TIMEOUT" --max-time "$TIMEOUT" -A "$UA")
if [ -n "$PROXY" ]; then
  CURL_BASE+=(-x "$PROXY")
fi

# Fetch URL and populate globals: HTTP_CODE, LATENCY_MS, CURL_RC
fetch_url() {
  local url="$1"
  local follow="$2"
  local meta
  : > "$RESP_HDR"
  : > "$RESP_BODY"

  local args=("${CURL_BASE[@]}" -D "$RESP_HDR" -o "$RESP_BODY" -w "%{http_code} %{time_total}")
  if [ "$follow" = "1" ]; then
    args+=(-L --max-redirs 5)
  fi
  args+=("$url")

  meta=$(curl "${args[@]}" 2>/dev/null)
  CURL_RC=$?
  HTTP_CODE=$(printf '%s' "$meta" | awk '{print $1}')
  local t_sec
  t_sec=$(printf '%s' "$meta" | awk '{print $2}')
  [ -z "$HTTP_CODE" ] && HTTP_CODE="000"
  if [ -n "$t_sec" ]; then
    LATENCY_MS=$(awk -v t="$t_sec" 'BEGIN { printf "%dms", int(t * 1000 + 0.5) }')
  else
    LATENCY_MS="-"
  fi
}

get_trace_field() {
  local key="$1"
  awk -F= -v k="$key" '$1 == k { sub(/\r$/, "", $2); print $2; exit }' "$RESP_BODY"
}

get_header_value() {
  local name="$1"
  grep -i "^${name}:" "$RESP_HDR" 2>/dev/null | tail -n 1 | sed 's/^[^:]*:[[:space:]]*//' | tr -d '\r'
}

json_str_field() {
  local key="$1"
  awk -v k="\"$key\"" '
    index($0, k) > 0 {
      line = $0
      sub(".*" k "[[:space:]]*:[[:space:]]*\"", "", line)
      sub("\".*", "", line)
      print line
      exit
    }
  ' "$RESP_BODY"
}

body_matches() {
  local pattern="$1"
  grep -qiE "$pattern" "$RESP_BODY" 2>/dev/null
}

header_matches() {
  local name="$1"
  local pattern="$2"
  get_header_value "$name" | grep -qiE "$pattern"
}

fetch_trace_loc() {
  local url="$1"
  fetch_url "$url" 0
  if [ "$CURL_RC" -eq 0 ] && [ "$HTTP_CODE" = "200" ]; then
    local loc
    loc=$(get_trace_field "loc")
    if [ -n "$loc" ]; then
      printf '%s' "$loc"
      return 0
    fi
  fi
  printf '%s' "-"
}

print_row() {
  local service="$1"
  local endpoint="$2"
  local code="$3"
  local latency="$4"
  local level="$5"
  local status="$6"
  local detail="$7"

  local color="$C_RESET"
  case "$level" in
    ok)   color="$C_GREEN" ;;
    warn) color="$C_YELLOW" ;;
    bad)  color="$C_RED" ;;
  esac

  printf "%-18s %-38s %-5s %-8s %s%-18s%s %s\n" \
    "$service" "$endpoint" "$code" "$latency" "$color" "$status" "$C_RESET" "$detail"
}

OK_COUNT=0
WARN_COUNT=0
BAD_COUNT=0

tally() {
  case "$1" in
    ok)   OK_COUNT=$((OK_COUNT + 1)) ;;
    warn) WARN_COUNT=$((WARN_COUNT + 1)) ;;
    bad)  BAD_COUNT=$((BAD_COUNT + 1)) ;;
  esac
}

echo "${C_BOLD}${C_CYAN}AI Exit Health Check${C_RESET}"
if [ -n "$PROXY" ]; then
  echo "Proxy   : $PROXY"
else
  echo "Proxy   : (direct / environment proxy)"
fi
echo "Timeout : ${TIMEOUT}s per endpoint"
echo "Time    : $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo ""

# 1. Cloudflare trace summary
CF_IP="-"
CF_LOC="-"
CF_COLO="-"
CF_WARP="-"
CF_CODE="000"
CF_LAT="-"
fetch_url "https://www.cloudflare.com/cdn-cgi/trace" 0
CF_CODE="$HTTP_CODE"
CF_LAT="$LATENCY_MS"
CF_RC="$CURL_RC"
if [ "$CF_RC" -eq 0 ] && [ "$CF_CODE" = "200" ]; then
  CF_IP=$(get_trace_field "ip"); [ -z "$CF_IP" ] && CF_IP="-"
  CF_LOC=$(get_trace_field "loc"); [ -z "$CF_LOC" ] && CF_LOC="-"
  CF_COLO=$(get_trace_field "colo"); [ -z "$CF_COLO" ] && CF_COLO="-"
  CF_WARP=$(get_trace_field "warp"); [ -z "$CF_WARP" ] && CF_WARP="-"
fi

# Optional ipinfo enrichment (graceful fallback)
IP_ORG="-"
IP_CITY="-"
IP_COUNTRY="-"
fetch_url "https://ipinfo.io/json" 0
if [ "$CURL_RC" -eq 0 ] && [ "$HTTP_CODE" = "200" ]; then
  tmp_v=$(json_str_field "org"); [ -n "$tmp_v" ] && IP_ORG="$tmp_v"
  tmp_v=$(json_str_field "city"); [ -n "$tmp_v" ] && IP_CITY="$tmp_v"
  tmp_v=$(json_str_field "country"); [ -n "$tmp_v" ] && IP_COUNTRY="$tmp_v"
fi

echo "${C_BOLD}Outbound Summary${C_RESET}"
echo "  Exit IP : $CF_IP"
echo "  Country : $CF_LOC (ipinfo: $IP_COUNTRY, city: $IP_CITY)"
echo "  CF POP  : $CF_COLO (warp: $CF_WARP)"
echo "  ASN/Org : $IP_ORG"
echo ""

printf "%s%-18s %-38s %-5s %-8s %-18s %s%s\n" \
  "$C_BOLD" "Service" "Endpoint" "HTTP" "Latency" "Status" "Detail" "$C_RESET"
printf "%s\n" "------------------------------------------------------------------------------------------------------------"

# Cloudflare Edge row
if [ "$CF_RC" -eq 0 ] && [ "$CF_CODE" = "200" ]; then
  print_row "Cloudflare Edge" "www.cloudflare.com/cdn-cgi/trace" "$CF_CODE" "$CF_LAT" "ok" "OK" "loc=$CF_LOC colo=$CF_COLO"
  tally ok
else
  print_row "Cloudflare Edge" "www.cloudflare.com/cdn-cgi/trace" "$CF_CODE" "$CF_LAT" "bad" "Unreachable" "curl_rc=$CF_RC"
  tally bad
fi

# Helper for API reachability endpoints (OpenAI / Anthropic)
check_api() {
  local name="$1"
  local host_label="$2"
  local url="$3"
  fetch_url "$url" 0
  local lvl="warn" st="Check" detail="unexpected status"
  if [ "$CURL_RC" -ne 0 ] || [ "$HTTP_CODE" = "000" ]; then
    lvl="bad"; st="Unreachable"; detail="curl_rc=$CURL_RC"
  elif body_matches "unsupported_country|region is not supported|country_not_supported"; then
    lvl="bad"; st="Blocked (Region)"; detail="region restricted"
  elif [ "$HTTP_CODE" = "403" ] && (header_matches "cf-mitigated" "challenge" || body_matches "cf-browser-verification|just a moment|attention required|error code: 1020"); then
    lvl="warn"; st="Challenge"; detail="Cloudflare WAF/1020"
  elif [ "$HTTP_CODE" = "400" ] || [ "$HTTP_CODE" = "401" ] || [ "$HTTP_CODE" = "405" ]; then
    lvl="ok"; st="OK (API Reachable)"; detail="auth/method required as expected"
  elif [ "$HTTP_CODE" = "200" ]; then
    lvl="ok"; st="OK"; detail="reachable"
  elif [ "$HTTP_CODE" = "403" ]; then
    lvl="bad"; st="Blocked (403)"; detail="access denied"
  elif [ "$HTTP_CODE" = "429" ]; then
    lvl="warn"; st="Rate Limited"; detail="HTTP 429"
  fi
  print_row "$name" "$host_label" "$HTTP_CODE" "$LATENCY_MS" "$lvl" "$st" "$detail"
  tally "$lvl"
}

# Helper for Web endpoints with optional cdn-cgi/trace loc lookup
check_web() {
  local name="$1"
  local host_label="$2"
  local url="$3"
  local trace_url="$4"
  local loc="-"
  local loc_prefix=""
  if [ -n "$trace_url" ]; then
    loc=$(fetch_trace_loc "$trace_url")
    loc_prefix="loc=$loc"
  fi
  fetch_url "$url" 0
  local lvl="warn" st="Check" detail="${loc_prefix:-unexpected status}"
  if [ "$CURL_RC" -ne 0 ] || [ "$HTTP_CODE" = "000" ]; then
    lvl="bad"; st="Unreachable"; detail="curl_rc=$CURL_RC"
  elif body_matches "unsupported_country|not available in your country|unavailable in your region|app unavailable|cannot currently be used in your country"; then
    lvl="bad"; st="Blocked (Region)"; detail="${loc_prefix:+$loc_prefix }region restricted"
  elif header_matches "location" "unavailable|unsupported|sorry"; then
    lvl="bad"; st="Blocked (Region)"; detail="${loc_prefix:+$loc_prefix }redirected to block page"
  elif header_matches "cf-mitigated" "challenge" || ([ "$HTTP_CODE" = "403" ] && body_matches "cf-browser-verification|just a moment|attention required|turnstile|error code: 1020"); then
    lvl="warn"; st="Challenge"; detail="${loc_prefix:+$loc_prefix }Cloudflare check"
  elif [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "301" ] || [ "$HTTP_CODE" = "302" ] || [ "$HTTP_CODE" = "303" ] || [ "$HTTP_CODE" = "307" ] || [ "$HTTP_CODE" = "308" ]; then
    lvl="ok"; st="OK"; detail="${loc_prefix:-reachable}"
  elif [ "$HTTP_CODE" = "403" ]; then
    lvl="bad"; st="Blocked (403)"; detail="${loc_prefix:+$loc_prefix }access denied"
  elif [ "$HTTP_CODE" = "429" ]; then
    lvl="warn"; st="Rate Limited"; detail="${loc_prefix:+$loc_prefix }HTTP 429"
  fi
  print_row "$name" "$host_label" "$HTTP_CODE" "$LATENCY_MS" "$lvl" "$st" "$detail"
  tally "$lvl"
}

check_api "OpenAI API" "api.openai.com/v1/models" "https://api.openai.com/v1/models"
check_web "ChatGPT Web" "chatgpt.com/" "https://chatgpt.com/" "https://chatgpt.com/cdn-cgi/trace"
check_web "Claude Web" "claude.ai/" "https://claude.ai/" "https://claude.ai/cdn-cgi/trace"
check_api "Anthropic API" "api.anthropic.com/v1/messages" "https://api.anthropic.com/v1/messages"

# Google Gemini Web
fetch_url "https://gemini.google.com/" 1
GEM_LVL="warn"; GEM_ST="Check"; GEM_DET="unexpected status"
if [ "$CURL_RC" -ne 0 ] || [ "$HTTP_CODE" = "000" ]; then
  GEM_LVL="bad"; GEM_ST="Unreachable"; GEM_DET="curl_rc=$CURL_RC"
elif body_matches "not supported in your country|isn.t currently supported in your country|gemini isn.t available in your country"; then
  GEM_LVL="bad"; GEM_ST="Blocked (Region)"; GEM_DET="region restricted"
elif [ "$HTTP_CODE" = "200" ]; then
  GEM_LVL="ok"; GEM_ST="OK"; GEM_DET="reachable"
elif [ "$HTTP_CODE" = "403" ]; then
  GEM_LVL="bad"; GEM_ST="Blocked (403)"; GEM_DET="access denied"
elif [ "$HTTP_CODE" = "429" ]; then
  GEM_LVL="warn"; GEM_ST="Rate Limited"; GEM_DET="HTTP 429"
fi
print_row "Google Gemini" "gemini.google.com/" "$HTTP_CODE" "$LATENCY_MS" "$GEM_LVL" "$GEM_ST" "$GEM_DET"
tally "$GEM_LVL"

# Gemini API
fetch_url "https://generativelanguage.googleapis.com/" 0
GAPI_LVL="warn"; GAPI_ST="Check"; GAPI_DET="unexpected status"
if [ "$CURL_RC" -ne 0 ] || [ "$HTTP_CODE" = "000" ]; then
  GAPI_LVL="bad"; GAPI_ST="Unreachable"; GAPI_DET="curl_rc=$CURL_RC"
elif body_matches "FAILED_PRECONDITION|User location is not supported"; then
  GAPI_LVL="bad"; GAPI_ST="Blocked (Region)"; GAPI_DET="location not supported"
elif [ "$HTTP_CODE" = "400" ] || [ "$HTTP_CODE" = "401" ] || [ "$HTTP_CODE" = "403" ] || [ "$HTTP_CODE" = "404" ]; then
  # Unauthenticated root requests commonly return 404/403 without region error text.
  if [ "$HTTP_CODE" = "403" ] && body_matches "not supported|forbidden by location"; then
    GAPI_LVL="bad"; GAPI_ST="Blocked (Region)"; GAPI_DET="location restricted"
  else
    GAPI_LVL="ok"; GAPI_ST="OK (API Reachable)"; GAPI_DET="root endpoint responded"
  fi
elif [ "$HTTP_CODE" = "200" ]; then
  GAPI_LVL="ok"; GAPI_ST="OK"; GAPI_DET="reachable"
fi
print_row "Gemini API" "generativelanguage.googleapis.com/" "$HTTP_CODE" "$LATENCY_MS" "$GAPI_LVL" "$GAPI_ST" "$GAPI_DET"
tally "$GAPI_LVL"

# Cursor API
fetch_url "https://api2.cursor.sh/" 0
CUR_LVL="warn"; CUR_ST="Check"; CUR_DET="unexpected status"
if [ "$CURL_RC" -ne 0 ] || [ "$HTTP_CODE" = "000" ]; then
  CUR_LVL="bad"; CUR_ST="Unreachable"; CUR_DET="curl_rc=$CURL_RC"
elif header_matches "cf-mitigated" "challenge"; then
  CUR_LVL="warn"; CUR_ST="Challenge"; CUR_DET="Cloudflare check"
elif [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "401" ] || [ "$HTTP_CODE" = "404" ] || [ "$HTTP_CODE" = "405" ] || [ "$HTTP_CODE" = "426" ]; then
  CUR_LVL="ok"; CUR_ST="OK (Reachable)"; CUR_DET="edge responded"
elif [ "$HTTP_CODE" = "403" ]; then
  CUR_LVL="warn"; CUR_ST="Check (403)"; CUR_DET="auth or policy response"
fi
print_row "Cursor" "api2.cursor.sh/" "$HTTP_CODE" "$LATENCY_MS" "$CUR_LVL" "$CUR_ST" "$CUR_DET"
tally "$CUR_LVL"

check_web "Perplexity" "www.perplexity.ai/" "https://www.perplexity.ai/" ""
check_web "xAI Grok" "grok.com/" "https://grok.com/" ""

echo ""
echo "${C_BOLD}Summary:${C_RESET} ${C_GREEN}${OK_COUNT} OK${C_RESET}, ${C_YELLOW}${WARN_COUNT} Warning${C_RESET}, ${C_RED}${BAD_COUNT} Blocked/Unreachable${C_RESET}"
echo "Note: Unauthenticated HTTP probes detect edge routing and region blocks only; confirm login/subscription behavior in a real session."
