#!/bin/bash

################################################################################
# Hetzner DNS DynDNS Update Script
# Modern implementation for the current Hetzner DNS API (v1)
#
# Supports both zone name and zone ID and updates DNS records
# automatically only when the IP address changes.
#
# Compatible with all legacy environment variables:
# - HETZNER_AUTH_API_TOKEN
# - HETZNER_ZONE_NAME or HETZNER_ZONE_ID
# - HETZNER_RECORD_NAME
# - HETZNER_RECORD_TTL (default: 60)
# - HETZNER_RECORD_TYPE (default: A)
# - HETZNER_IP_OVERRIDE (optional: fixed IP instead of web lookup)
#
# API documentation: https://docs.hetzner.cloud/reference/cloud#tag/zones
################################################################################

set -o pipefail

# Constants
readonly API_ENDPOINT="${HETZNER_API_ENDPOINT:-https://api.hetzner.cloud/v1}"
# Timeouts for all curl calls (seconds)
readonly CURL_TIMEOUTS=(--connect-timeout 5 --max-time 15)
# Pause before the single retry on HTTP 429/5xx
readonly RETRY_DELAY=2
# Upper limit and interval when waiting for asynchronous actions (seconds)
readonly ACTION_TIMEOUT=60
readonly ACTION_POLL_INTERVAL=2
readonly SCRIPT_NAME="$(basename "$0")"

# Global variables
auth_api_token="${HETZNER_AUTH_API_TOKEN:-}"
zone_id="${HETZNER_ZONE_ID:-}"
zone_name="${HETZNER_ZONE_NAME:-}"
record_id="${HETZNER_RECORD_ID:-}"
record_name="${HETZNER_RECORD_NAME:-}"
record_ttl="${HETZNER_RECORD_TTL:-60}"
record_type="${HETZNER_RECORD_TYPE:-A}"
verbose="${HETZNER_VERBOSE:-false}"
force_colors="false"
__retval=""  # Global return variable for functions that return values

# Colors are initialized later after argument parsing

################################################################################
# Helper functions
################################################################################

# Logging with timestamp
log() {
    local level="$1"
    shift
    local message="$@"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')

    case "$level" in
        ERROR)
            echo -e "${RED}[${timestamp}] ERROR: ${message}${NC}" >&2
            ;;
        WARN)
            echo -e "${YELLOW}[${timestamp}] WARN: ${message}${NC}" >&2
            ;;
        INFO)
            echo -e "${GREEN}[${timestamp}] INFO: ${message}${NC}"
            ;;
        DEBUG)
            if [[ "$verbose" == "true" ]]; then
                echo -e "${BLUE}[${timestamp}] DEBUG: ${message}${NC}" >&2
            fi
            ;;
    esac
}

# Helper function for API calls
# Return: 0 = 2xx (body in $__retval), 4 = HTTP 404 (only if allow_404=true),
#         1 = error
api_call() {
    local method="$1"
    local endpoint="$2"
    local data="$3"
    local allow_404="${4:-false}"

    local curl_args=(
        -s
        "${CURL_TIMEOUTS[@]}"
        -X "$method"
        -H "Authorization: Bearer ${auth_api_token}"
        -H "Content-Type: application/json"
        -w $'\n%{http_code}'
    )

    log DEBUG "API request: $method $endpoint"
    if [[ -n "$data" ]]; then
        # Validate JSON payload
        if ! echo "$data" | jq . &>/dev/null; then
            log ERROR "Invalid JSON payload: $data"
            return 1
        fi
        curl_args+=(-d "$data")
        log DEBUG "Payload (formatted): $(echo "$data" | jq -c .)"
    fi

    local attempt raw http_code body
    for attempt in 1 2; do
        raw=$(curl "${curl_args[@]}" "${API_ENDPOINT}${endpoint}")
        local curl_rc=$?
        if [[ $curl_rc -ne 0 ]]; then
            log ERROR "API call failed (curl exit $curl_rc): $method $endpoint"
            return 1
        fi

        http_code="${raw##*$'\n'}"
        body="${raw%$'\n'*}"

        # On 429 and 5xx: retry once after a short pause
        if [[ $attempt -eq 1 && ( "$http_code" == "429" || "$http_code" == 5?? ) ]]; then
            log WARN "HTTP $http_code on $method $endpoint, retrying in ${RETRY_DELAY}s"
            sleep "$RETRY_DELAY"
            continue
        fi
        break
    done

    log DEBUG "API response (HTTP $http_code): $body"

    if [[ "$http_code" == 2?? ]]; then
        __retval="$body"
        return 0
    fi

    if [[ "$http_code" == "404" && "$allow_404" == "true" ]]; then
        return 4
    fi

    local error_info
    error_info=$(echo "$body" | jq -r '.error | "\(.code // "?"): \(.message // "?")"' 2>/dev/null)
    [[ -z "$error_info" ]] && error_info="${body:0:200}"
    log ERROR "API error: HTTP $http_code, $error_info ($method $endpoint)"
    return 1
}

# Validate IPv4 (octets 0-255, no leading zeros)
is_valid_ipv4() {
    local octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
    [[ "$1" =~ ^${octet}\.${octet}\.${octet}\.${octet}$ ]]
}

# Validate IPv6 (rough check)
is_valid_ipv6() {
    [[ "$1" == *:* ]] && [[ "$1" =~ ^[0-9a-fA-F:]+$ ]]
}

# Get the public IPv4 address
get_public_ipv4() {
    local ipv4

    # Method 1: ipify (IPv4 forced)
    ipv4=$(curl -s "${CURL_TIMEOUTS[@]}" -4 "https://api.ipify.org?format=text" 2>/dev/null | tr -d '[:space:]')

    if ! is_valid_ipv4 "$ipv4"; then
        # Method 2: icanhazip (IPv4 forced)
        ipv4=$(curl -s "${CURL_TIMEOUTS[@]}" -4 "https://icanhazip.com" 2>/dev/null | tr -d '[:space:]')
    fi

    if ! is_valid_ipv4 "$ipv4"; then
        log ERROR "Could not determine public IPv4 address"
        return 1
    fi

    __retval="$ipv4"
}

# Get the public IPv6 address
get_public_ipv6() {
    local ipv6

    # Method 1: IPv6-specific service
    ipv6=$(curl -s "${CURL_TIMEOUTS[@]}" -6 "https://api6.ipify.org?format=text" 2>/dev/null | tr -d '[:space:]')

    if ! is_valid_ipv6 "$ipv6"; then
        # Method 2: Alternative
        ipv6=$(curl -s "${CURL_TIMEOUTS[@]}" -6 "https://icanhazip.com" 2>/dev/null | tr -d '[:space:]')
    fi

    if ! is_valid_ipv6 "$ipv6"; then
        log ERROR "Could not determine public IPv6 address"
        return 1
    fi

    __retval="$ipv6"
}

# Determine the current public IP based on record type
get_current_ip() {
    local type="$1"

    # Optional override (e.g. IP from the router), skips the web services
    if [[ -n "${HETZNER_IP_OVERRIDE:-}" ]]; then
        local override="$HETZNER_IP_OVERRIDE"
        case "$type" in
            A)    is_valid_ipv4 "$override" ;;
            AAAA) is_valid_ipv6 "$override" ;;
            *)    false ;;
        esac || {
            log ERROR "HETZNER_IP_OVERRIDE is not a valid $type address: $override"
            return 1
        }
        __retval="$override"
        return 0
    fi

    case "$type" in
        A)
            get_public_ipv4
            ;;
        AAAA)
            get_public_ipv6
            ;;
        *)
            log ERROR "Unknown record type: $type"
            return 1
            ;;
    esac
}

# URL-encode path/query values ("@" for the zone apex is preserved)
urlencode() {
    local encoded
    encoded=$(jq -rn --arg n "$1" '$n|@uri')
    __retval="${encoded//%40/@}"
}

# Look up zone ID by zone name
get_zone_id_by_name() {
    local name="$1"

    log DEBUG "Looking up zone ID for zone: $name"

    urlencode "$name"
    api_call GET "/zones?name=$__retval" || return 1
    local response="$__retval"

    local found_id
    found_id=$(echo "$response" | jq -r '.zones[0].id' 2>/dev/null)

    if [[ -z "$found_id" ]] || [[ "$found_id" == "null" ]]; then
        log ERROR "Zone not found: $name"
        return 1
    fi

    __retval="$found_id"
}

# Validate zone ID
validate_zone_id() {
    local zone_id="$1"

    log DEBUG "Validating zone ID: $zone_id"

    urlencode "$zone_id"
    api_call GET "/zones/$__retval" || return 1
    local response="$__retval"

    # Check that the zone structure is present
    if echo "$response" | jq -e '.zone' &>/dev/null 2>&1; then
        log DEBUG "Zone validated: $zone_id"
        __retval="$zone_id"
        return 0
    fi

    log DEBUG "Validation failed. API response: $response"
    return 1
}

# Fetch one specific RRSet directly (GET /zones/{id}/rrsets/{name}/{type})
# Return: 0 = found (RRSet JSON in $__retval), 1 = does not exist (404), 2 = error
find_record() {
    local zone_id="$1"
    local record_name="$2"
    local record_type="$3"

    log DEBUG "Looking up record: name=$record_name, type=$record_type"

    urlencode "$zone_id"
    local zone_enc="$__retval"
    urlencode "$record_name"
    local name_enc="$__retval"

    api_call GET "/zones/$zone_enc/rrsets/$name_enc/$record_type" "" true
    local rc=$?

    if [[ $rc -eq 4 ]]; then
        log DEBUG "Record not found: $record_name ($record_type)"
        return 1
    elif [[ $rc -ne 0 ]]; then
        return 2
    fi

    __retval=$(echo "$__retval" | jq -c '.rrset')
}

# Extract the current IP from a record
extract_record_value() {
    local rrset="$1"

    # A record's value is an array of records
    __retval=$(echo "$rrset" | jq -r '.records[0].value' 2>/dev/null)
}

# Number of records in the RRSet
count_record_values() {
    __retval=$(echo "$1" | jq -r '.records | length' 2>/dev/null)
}

# Wait until an action has finished (success/error), with an upper limit
wait_for_action() {
    local response="$1"
    local action_id
    action_id=$(echo "$response" | jq -r '.action.id // empty' 2>/dev/null)

    if [[ -z "$action_id" ]]; then
        log DEBUG "No action in the response, nothing to wait for"
        return 0
    fi

    local waited=0 status action
    while true; do
        api_call GET "/actions/$action_id" || return 1
        action="$__retval"
        status=$(echo "$action" | jq -r '.action.status' 2>/dev/null)

        case "$status" in
            success)
                log DEBUG "Action $action_id succeeded"
                return 0
                ;;
            error)
                log ERROR "Action $action_id failed: $(echo "$action" | jq -r '.action.error | "\(.code): \(.message)"' 2>/dev/null)"
                return 1
                ;;
        esac

        if [[ $waited -ge $ACTION_TIMEOUT ]]; then
            log ERROR "Action $action_id did not finish within ${ACTION_TIMEOUT}s (status: $status)"
            return 1
        fi
        sleep "$ACTION_POLL_INTERVAL"
        waited=$((waited + ACTION_POLL_INTERVAL))
    done
}

# Create a new record
create_record() {
    local zone_id="$1"
    local record_name="$2"
    local record_type="$3"
    local record_value="$4"
    local ttl="$5"

    log INFO "Creating new record: $record_name ($record_type) = $record_value"

    local payload
    payload=$(jq -nc --arg name "$record_name" --arg type "$record_type" \
        --arg value "$record_value" --argjson ttl "$ttl" \
        '{name: $name, type: $type, ttl: $ttl, records: [{value: $value}]}') || return 1

    urlencode "$zone_id"
    api_call POST "/zones/$__retval/rrsets" "$payload" || return 1
    wait_for_action "$__retval"
}

# Replace the records of an existing RRSet in place (set_records),
# no DELETE -> no NXDOMAIN window
update_record() {
    local zone_id="$1"
    local record_name="$2"
    local record_type="$3"
    local record_value="$4"
    local ttl="$5"
    local current_ttl="$6"

    log INFO "Updating record: $record_name ($record_type) = $record_value"

    urlencode "$zone_id"
    local zone_enc="$__retval"
    urlencode "$record_name"
    local base="/zones/$zone_enc/rrsets/$__retval/$record_type/actions"
    local payload

    payload=$(jq -nc --arg value "$record_value" '{records: [{value: $value}]}') || return 1
    api_call POST "$base/set_records" "$payload" || return 1
    wait_for_action "$__retval" || return 1

    # Only change the TTL if it actually differs
    if [[ "$current_ttl" != "$ttl" ]]; then
        log INFO "TTL changes: $current_ttl -> $ttl"
        payload=$(jq -nc --argjson ttl "$ttl" '{ttl: $ttl}') || return 1
        api_call POST "$base/change_ttl" "$payload" || return 1
        wait_for_action "$__retval" || return 1
    fi
}

# Prevent overlapping runs per zone+record (needs flock, otherwise only a warning)
acquire_lock() {
    if ! command -v flock &>/dev/null; then
        log WARN "flock not available, running without lock"
        return 0
    fi

    local key="${zone_id:-$zone_name}_${record_name}_${record_type}"
    key="${key//[^A-Za-z0-9._-]/_}"
    local lock_file="${XDG_RUNTIME_DIR:-/tmp}/hetzner-dyndns-${key}.lock"

    if ! { exec 9>"$lock_file"; } 2>/dev/null; then
        log WARN "Lock file $lock_file is not writable, running without lock"
        return 0
    fi

    if ! flock -n 9; then
        log INFO "Another run for $record_name ($record_type) is active, skipping"
        exit 0
    fi
}

# Show help
show_help() {
    cat <<EOF
${BLUE}Hetzner DNS DynDNS Update Script${NC}

${YELLOW}USAGE:${NC}
  $SCRIPT_NAME [-z <Zone ID> | -Z <Zone Name>] -n <Record Name> [OPTIONS]

${YELLOW}REQUIRED PARAMETERS:${NC}
  -z <Zone ID>         Zone ID (alternative to -Z)
  -Z <Zone Name>       Zone name (alternative to -z), e.g. example.com
  -n <Record Name>     Name of the record, e.g. dyn or @ for zone apex

${YELLOW}OPTIONAL PARAMETERS:${NC}
  -t <TTL>            Time To Live in seconds (default: 60)
  -T <Record Type>    Record type: A (IPv4) or AAAA (IPv6) (default: A)
  -r <Record ID>      Record ID (deprecated, determined automatically)
  -v                  Verbose mode (debug output)
  -C                  Force colors (even when not writing to a terminal)
  -h                  Show this help

${YELLOW}ENVIRONMENT VARIABLES:${NC}
  HETZNER_AUTH_API_TOKEN    API token (required)
  HETZNER_ZONE_ID           Zone ID
  HETZNER_ZONE_NAME         Zone name
  HETZNER_RECORD_NAME       Record name
  HETZNER_RECORD_TTL        TTL (default: 60)
  HETZNER_RECORD_TYPE       Record type (default: A)
  HETZNER_IP_OVERRIDE       Use a fixed IP instead of the web lookup (optional)
  HETZNER_VERBOSE           Verbose mode (true/false)
  HETZNER_API_ENDPOINT      Override the API base URL (e.g. for tests)
  NO_COLOR                  Disable colors (even when writing to a terminal)

${YELLOW}EXAMPLES:${NC}
  # With zone name and command-line parameters
  HETZNER_AUTH_API_TOKEN='your-token' \\
    $SCRIPT_NAME -Z example.com -n dyn

  # With zone name and IPv6
  HETZNER_AUTH_API_TOKEN='your-token' \\
    $SCRIPT_NAME -Z example.com -n dyn -T AAAA

  # With zone ID
  HETZNER_AUTH_API_TOKEN='your-token' \\
    $SCRIPT_NAME -z 98jFjsd8dh1GHasdf7a8hJG7 -n dyn

  # Using environment variables only
  export HETZNER_AUTH_API_TOKEN='your-token'
  export HETZNER_ZONE_NAME='example.com'
  export HETZNER_RECORD_NAME='dyn'
  $SCRIPT_NAME

${YELLOW}CRON EXAMPLE:${NC}
  # Update every 5 minutes
  */5 * * * * HETZNER_AUTH_API_TOKEN='your-token' /usr/local/bin/dyndns.sh -Z example.com -n dyn

${YELLOW}DOCUMENTATION:${NC}
  https://docs.hetzner.cloud/reference/cloud#tag/zones

EOF
}

################################################################################
# Main function
################################################################################

main() {
    # Validate required arguments
    if [[ -z "$auth_api_token" ]]; then
        log ERROR "HETZNER_AUTH_API_TOKEN is not set"
        exit 1
    fi

    if [[ -z "$record_name" ]]; then
        log ERROR "Record name not specified (-n)"
        show_help
        exit 1
    fi

    if [[ -z "$zone_id" && -z "$zone_name" ]]; then
        log ERROR "Either zone ID (-z) or zone name (-Z) is required"
        show_help
        exit 1
    fi

    if [[ -n "$zone_id" && -n "$zone_name" ]]; then
        log WARN "Both zone ID and zone name specified, using zone ID"
    fi

    if ! [[ "$record_ttl" =~ ^[0-9]+$ ]]; then
        log ERROR "TTL must be an integer: $record_ttl"
        exit 1
    fi

    acquire_lock

    # Determine zone ID
    if [[ -z "$zone_id" ]]; then
        log INFO "Looking up zone ID for zone: $zone_name"
        get_zone_id_by_name "$zone_name" || {
            log ERROR "Could not determine zone ID"
            exit 1
        }
        zone_id="$__retval"
        log INFO "Zone ID found: $zone_id"
    else
        log INFO "Verifying zone ID: $zone_id"
        if ! validate_zone_id "$zone_id"; then
            log ERROR "Zone ID invalid or unreachable: $zone_id"
            exit 1
        fi
        log INFO "Zone ID is valid"
    fi

    # Determine current public IP
    log INFO "Determining current public IP ($record_type)..."
    get_current_ip "$record_type" || {
        log ERROR "Could not determine public IP"
        exit 1
    }
    local current_ip="$__retval"
    log INFO "Current IP: $current_ip"

    # Look up existing record
    find_record "$zone_id" "$record_name" "$record_type"
    local find_rc=$?

    if [[ $find_rc -eq 2 ]]; then
        log ERROR "Could not query record"
        exit 1
    elif [[ $find_rc -eq 0 ]]; then
        # Record exists, check whether an update is needed
        local existing_record="$__retval"
        local existing_ip existing_count existing_ttl
        extract_record_value "$existing_record"
        existing_ip="$__retval"
        count_record_values "$existing_record"
        existing_count="$__retval"
        existing_ttl=$(echo "$existing_record" | jq -r '.ttl // "null"' 2>/dev/null)

        log INFO "Existing record found: $record_name ($record_type) = $existing_ip"

        if [[ "$existing_count" -gt 1 ]]; then
            log WARN "RRSet has $existing_count records, setting it to exactly one value: $current_ip"
        elif [[ "$existing_ip" == "$current_ip" ]]; then
            log INFO "IP address has not changed, no update needed"
            exit 0
        else
            log INFO "IP address has changed: $existing_ip -> $current_ip"
        fi

        update_record "$zone_id" "$record_name" "$record_type" "$current_ip" "$record_ttl" "$existing_ttl" || {
            log ERROR "Could not update record"
            exit 1
        }
        log INFO "Record successfully updated"
    else
        # Record does not exist, create it
        log INFO "Record does not exist, creating new record"
        create_record "$zone_id" "$record_name" "$record_type" "$current_ip" "$record_ttl" || {
            log ERROR "Could not create record"
            exit 1
        }
        log INFO "Record successfully created"
    fi

    log INFO "DynDNS update complete: $record_name ($record_type) = $current_ip"
    exit 0
}

################################################################################
# Argument parsing
################################################################################

# First quick pass for the color option only
while getopts "z:Z:n:r:t:T:vCh" opt 2>/dev/null; do
    [[ $opt == "C" ]] && force_colors="true"
done

# Initialize colors based on the force_colors flag BEFORE other functions are called
if [[ "$force_colors" == "true" ]] || ([[ -t 1 ]] && [[ "${NO_COLOR:-}" != "1" ]]); then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    NC='\033[0m'
else
    RED=''
    GREEN=''
    YELLOW=''
    BLUE=''
    NC=''
fi

# Reset OPTIND for full processing
OPTIND=1

# Main loop over all arguments
while getopts "z:Z:n:r:t:T:vCh" opt; do
    case $opt in
        z)
            zone_id="$OPTARG"
            ;;
        Z)
            zone_name="$OPTARG"
            ;;
        n)
            record_name="$OPTARG"
            ;;
        r)
            record_id="$OPTARG"
            ;;
        t)
            record_ttl="$OPTARG"
            ;;
        T)
            record_type="$OPTARG"
            ;;
        v)
            verbose="true"
            ;;
        C)
            # Force colors - set the variable before the colors are initialized
            force_colors="true"
            ;;
        h)
            show_help
            exit 0
            ;;
        *)
            show_help
            exit 1
            ;;
    esac
done

# Start main function
main
