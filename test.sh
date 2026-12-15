#!/bin/bash

################################################################################
# Test script for Hetzner DynDNS
#
# Runs various tests to verify that dyndns.sh is correctly configured
# and working.
################################################################################

set -o pipefail

readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m'

# Test counters
tests_total=0
tests_passed=0
tests_failed=0

################################################################################
# Helper functions
################################################################################

test_header() {
    echo -e "\n${BLUE}=== $1 ===${NC}\n"
}

test_pass() {
    ((tests_passed++))
    ((tests_total++))
    echo -e "${GREEN}✓ PASS${NC}: $1"
}

test_fail() {
    ((tests_failed++))
    ((tests_total++))
    echo -e "${RED}✗ FAIL${NC}: $1"
}

test_skip() {
    echo -e "${YELLOW}⊘ SKIP${NC}: $1"
}

test_info() {
    echo -e "${BLUE}ℹ INFO${NC}: $1"
}

summary() {
    echo -e "\n${BLUE}=== Test Summary ===${NC}"
    echo -e "Total:  ${YELLOW}$tests_total${NC}"
    echo -e "Passed: ${GREEN}$tests_passed${NC}"
    echo -e "Failed: ${RED}$tests_failed${NC}"
    
    if [[ $tests_failed -eq 0 ]] && [[ $tests_total -gt 0 ]]; then
        echo -e "\n${GREEN}✓ All tests passed!${NC}"
        return 0
    else
        echo -e "\n${RED}✗ Some tests failed${NC}"
        return 1
    fi
}

################################################################################
# Prerequisite Tests
################################################################################

test_prerequisites() {
    test_header "Check prerequisites"
    
    # curl
    if command -v curl &> /dev/null; then
        test_pass "curl is installed"
    else
        test_fail "curl is NOT installed"
        return 1
    fi
    
    # jq
    if command -v jq &> /dev/null; then
        test_pass "jq is installed"
    else
        test_fail "jq is NOT installed"
        return 1
    fi
    
    # bash
    if [[ ${BASH_VERSINFO[0]} -ge 4 ]]; then
        test_pass "Bash 4.0+ is installed (version ${BASH_VERSION})"
    else
        test_fail "Bash 4.0+ required (current version ${BASH_VERSION})"
        return 1
    fi
}

################################################################################
# Script Tests
################################################################################

test_script_exists() {
    test_header "Check script exists"
    
    if [[ -f "./dyndns.sh" ]]; then
        test_pass "dyndns.sh exists"
    else
        test_fail "dyndns.sh not found"
        return 1
    fi
}

test_script_executable() {
    test_header "Check script permissions"
    
    if [[ -x "./dyndns.sh" ]]; then
        test_pass "dyndns.sh is executable"
    else
        test_fail "dyndns.sh is NOT executable"
        test_info "Run: chmod +x dyndns.sh"
    fi
}

test_script_syntax() {
    test_header "Check Bash syntax"
    
    if bash -n ./dyndns.sh 2>/dev/null; then
        test_pass "dyndns.sh has valid Bash syntax"
    else
        test_fail "dyndns.sh has syntax errors"
        bash -n ./dyndns.sh
    fi
}

test_help_output() {
    test_header "Check help output"
    
    local help_output
    help_output=$("./dyndns.sh" -h 2>&1)
    
    if echo "$help_output" | grep -q "USAGE"; then
        test_pass "Help text contains 'USAGE'"
    else
        test_fail "Help text malformed"
    fi
    
    if echo "$help_output" | grep -q "REQUIRED PARAMETERS"; then
        test_pass "Help text contains 'REQUIRED PARAMETERS'"
    else
        test_fail "Help text malformed"
    fi
    
    if echo "$help_output" | grep -q "EXAMPLES"; then
        test_pass "Help text contains 'EXAMPLES'"
    else
        test_fail "Help text malformed"
    fi
}

################################################################################
# Configuration tests
################################################################################

test_environment_variables() {
    test_header "Environment variable support"
    
    if grep -q "HETZNER_AUTH_API_TOKEN" dyndns.sh; then
        test_pass "HETZNER_AUTH_API_TOKEN is supported"
    else
        test_fail "HETZNER_AUTH_API_TOKEN is NOT supported"
    fi
    
    if grep -q "HETZNER_ZONE_NAME" dyndns.sh; then
        test_pass "HETZNER_ZONE_NAME is supported"
    else
        test_fail "HETZNER_ZONE_NAME is NOT supported"
    fi
    
    if grep -q "HETZNER_ZONE_ID" dyndns.sh; then
        test_pass "HETZNER_ZONE_ID is supported"
    else
        test_fail "HETZNER_ZONE_ID is NOT supported"
    fi
    
    if grep -q "HETZNER_RECORD_NAME" dyndns.sh; then
        test_pass "HETZNER_RECORD_NAME is supported"
    else
        test_fail "HETZNER_RECORD_NAME is NOT supported"
    fi
}

################################################################################
# API tests
################################################################################

test_api_connectivity() {
    test_header "Check API connectivity"
    
    if curl -s "https://api.hetzner.cloud/v1/zones" \
        -H "Authorization: Bearer invalid-token" | jq . > /dev/null 2>&1; then
        test_pass "Hetzner API is reachable"
    else
        test_fail "Hetzner API is NOT reachable"
    fi
}

test_ipv4_detection() {
    test_header "Test IPv4 detection"
    
    local ipv4
    ipv4=$(curl -s "https://api.ipify.org?format=text" 2>/dev/null)
    
    if [[ $ipv4 =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        test_pass "Public IPv4 detected: $ipv4"
    else
        test_fail "Could not determine public IPv4"
    fi
}

test_ipv6_detection() {
    test_header "Test IPv6 detection"
    
    local ipv6
    ipv6=$(curl -s -6 "https://api6.ipify.org?format=text" 2>/dev/null)
    
    if [[ -n "$ipv6" ]] && [[ "$ipv6" =~ ^[0-9a-fA-F:]+$ ]]; then
        test_pass "Public IPv6 detected: $ipv6"
    else
        test_skip "IPv6 is not available on this system"
    fi
}

################################################################################
# Config file tests
################################################################################

test_config_example() {
    test_header "Check config examples"
    
    if [[ -f "config-examples.sh" ]]; then
        test_pass "config-examples.sh exists"
        
        if bash -n config-examples.sh 2>/dev/null; then
            test_pass "config-examples.sh has valid syntax"
        else
            test_fail "config-examples.sh has syntax errors"
        fi
    else
        test_fail "config-examples.sh not found"
    fi
}

test_readme() {
    test_header "Check documentation"
    
    if [[ -f "README.md" ]]; then
        test_pass "README.md exists"
        
        if grep -q "Installation" README.md; then
            test_pass "README contains 'Installation'"
        else
            test_fail "README missing 'Installation' section"
        fi
        
        if grep -iq "example" README.md; then
            test_pass "README contains examples"
        else
            test_fail "README missing examples section"
        fi
        
        if grep -q "Cron" README.md; then
            test_pass "README contains cron information"
        else
            test_fail "README missing cron information"
        fi
    else
        test_fail "README.md not found"
    fi
}

################################################################################
# Integration tests
################################################################################

test_no_token_error() {
    test_header "Error handling: missing API token"
    
    local output
    output=$("./dyndns.sh" -Z "example.com" -n "dyn" 2>&1)
    
    if echo "$output" | grep -q "HETZNER_AUTH_API_TOKEN"; then
        test_pass "Script outputs a meaningful error message"
    else
        test_fail "Error message not meaningful"
    fi
}

test_help_flag() {
    test_header "Test help flag"
    
    local exit_code
    "./dyndns.sh" -h > /dev/null 2>&1
    exit_code=$?
    
    if [[ $exit_code -eq 0 ]]; then
        test_pass "Help flag (-h) works correctly"
    else
        test_fail "Help flag (-h) returned an error"
    fi
}

################################################################################
# Mock API tests (local stub, no network/token needed, requires python3)
################################################################################

MOCK_DIR=""
MOCK_PID=""

write_mock_server() {
    cat > "$MOCK_DIR/mock.py" <<'PYEOF'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

scenario, logfile, portfile = sys.argv[1:4]
hits = {"rrset_get": 0}

def rrset(values, ttl):
    return {"rrset": {"name": "dyn", "type": "A", "ttl": ttl,
                      "records": [{"value": v} for v in values]}}

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def handle_any(self, method):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n).decode() if n else ""
        with open(logfile, "a") as f:
            f.write("%s %s %s\n" % (method, self.path, body))
        path = self.path
        err404 = {"error": {"code": "not_found", "message": "not found"}}
        if scenario == "zone404" and path.startswith("/zones"):
            return self.send(404, err404)
        if path.startswith("/zones?name="):
            return self.send(200, {"zones": [{"id": 1, "name": "example.com"}]})
        if path == "/zones/1":
            return self.send(200, {"zone": {"id": 1}})
        if path.startswith("/actions/"):
            if scenario == "action_error":
                return self.send(200, {"action": {"id": 7, "status": "error",
                    "error": {"code": "action_failed", "message": "boom"}}})
            return self.send(200, {"action": {"id": 7, "status": "success", "error": None}})
        if path == "/zones/1/rrsets/dyn/A" and method == "GET":
            hits["rrset_get"] += 1
            if scenario == "server_error":
                return self.send(500, {"error": {"code": "server_error", "message": "oops"}})
            if scenario == "retry429" and hits["rrset_get"] == 1:
                return self.send(429, {"error": {"code": "rate_limit_exceeded", "message": "slow down"}})
            if scenario == "create":
                return self.send(404, err404)
            if scenario == "nochange":
                return self.send(200, rrset(["192.0.2.1"], 60))
            if scenario == "multi":
                return self.send(200, rrset(["192.0.2.1", "192.0.2.99"], 60))
            if scenario == "ttl":
                return self.send(200, rrset(["192.0.2.50"], 300))
            return self.send(200, rrset(["192.0.2.50"], 60))
        if method == "POST" and path.startswith("/zones/1/rrsets"):
            return self.send(201, {"action": {"id": 7, "status": "running"}})
        return self.send(404, err404)
    def do_GET(self): self.handle_any("GET")
    def do_POST(self): self.handle_any("POST")
    def do_PUT(self): self.handle_any("PUT")
    def do_DELETE(self): self.handle_any("DELETE")

srv = HTTPServer(("127.0.0.1", 0), H)
open(portfile, "w").write(str(srv.server_address[1]))
srv.serve_forever()
PYEOF
}

# run_mock <scenario> [extra dyndns args...]  -> setzt MOCK_OUT, MOCK_RC, Log in $MOCK_DIR/req.log
run_mock() {
    local scenario="$1"; shift
    rm -f "$MOCK_DIR/req.log" "$MOCK_DIR/port"
    : > "$MOCK_DIR/req.log"
    python3 "$MOCK_DIR/mock.py" "$scenario" "$MOCK_DIR/req.log" "$MOCK_DIR/port" &
    MOCK_PID=$!
    local i
    for i in $(seq 1 100); do [[ -s "$MOCK_DIR/port" ]] && break; sleep 0.1; done
    MOCK_OUT=$(NO_COLOR=1 HETZNER_API_ENDPOINT="http://127.0.0.1:$(cat "$MOCK_DIR/port")" \
        HETZNER_AUTH_API_TOKEN="dummy-token" HETZNER_IP_OVERRIDE="192.0.2.1" \
        ./dyndns.sh "$@" 2>&1)
    MOCK_RC=$?
    kill "$MOCK_PID" 2>/dev/null
    wait "$MOCK_PID" 2>/dev/null
}

mock_log_has() { grep -qE "$1" "$MOCK_DIR/req.log"; }

test_mock_api() {
    test_header "Mock API: create, update, no-change, error cases"

    if ! command -v python3 &> /dev/null; then
        test_skip "python3 not available, mock tests skipped"
        return 0
    fi

    MOCK_DIR=$(mktemp -d)
    write_mock_server

    # Create (404 -> POST /rrsets)
    run_mock create -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && mock_log_has '^POST /zones/1/rrsets \{.*"name":"dyn".*"192.0.2.1"'; then
        test_pass "Create: record missing (404) -> POST /rrsets, exit 0"
    else
        test_fail "Create failed (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Update in place
    run_mock update -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && mock_log_has '^POST /zones/1/rrsets/dyn/A/actions/set_records \{"records":\[\{"value":"192.0.2.1"\}\]\}' \
        && ! mock_log_has '^DELETE|^PUT' && ! mock_log_has 'change_ttl'; then
        test_pass "Update: set_records, no DELETE/PUT, no TTL change when TTL is equal"
    else
        test_fail "Update failed (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Update with changed TTL
    run_mock ttl -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && mock_log_has 'actions/set_records' && mock_log_has 'actions/change_ttl \{"ttl":60\}'; then
        test_pass "Update: change_ttl only when the TTL differs"
    else
        test_fail "TTL update failed (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # No change
    run_mock nochange -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && echo "$MOCK_OUT" | grep -q "no update needed" && ! mock_log_has '^(POST|PUT|DELETE)'; then
        test_pass "No-change: no write requests, exit 0"
    else
        test_fail "No-change failed (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Multiple records -> set to a single value
    run_mock multi -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && echo "$MOCK_OUT" | grep -q "WARN" && mock_log_has 'actions/set_records'; then
        test_pass "Multi-record: warning and set_records to a single value"
    else
        test_fail "Multi-record failed (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # 429 -> one retry, then success
    run_mock retry429 -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && [[ $(grep -c '^GET /zones/1/rrsets/dyn/A' "$MOCK_DIR/req.log") -eq 2 ]]; then
        test_pass "HTTP 429: one retry, then success"
    else
        test_fail "429 retry failed (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # 5xx -> one retry, then error (and no create attempt)
    run_mock server_error -Z example.com -n dyn
    if [[ $MOCK_RC -ne 0 ]] && [[ $(grep -c '^GET /zones/1/rrsets/dyn/A' "$MOCK_DIR/req.log") -eq 2 ]] \
        && ! mock_log_has '^POST' && echo "$MOCK_OUT" | grep -q "HTTP 500"; then
        test_pass "HTTP 5xx: one retry, then error exit, no accidental create"
    else
        test_fail "5xx behavior wrong (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Action ends with error
    run_mock action_error -Z example.com -n dyn
    if [[ $MOCK_RC -ne 0 ]] && echo "$MOCK_OUT" | grep -q "action_failed"; then
        test_pass "Action error leads to error exit"
    else
        test_fail "Action error not detected (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Invalid zone
    run_mock zone404 -z 999 -n dyn
    if [[ $MOCK_RC -ne 0 ]]; then
        test_pass "Invalid zone: error exit"
    else
        test_fail "Invalid zone returned exit 0"
    fi

    # Invalid TTL
    run_mock update -Z example.com -n dyn -t abc
    if [[ $MOCK_RC -ne 0 ]]; then
        test_pass "Invalid TTL: error exit"
    else
        test_fail "Invalid TTL returned exit 0"
    fi

    # Invalid IP override (fails before any API access)
    local out
    out=$(NO_COLOR=1 HETZNER_AUTH_API_TOKEN="dummy-token" HETZNER_IP_OVERRIDE="999.1.1.1" \
        HETZNER_API_ENDPOINT="http://127.0.0.1:1" ./dyndns.sh -z 1 -n dyn 2>&1)
    if [[ $? -ne 0 ]]; then
        test_pass "Invalid HETZNER_IP_OVERRIDE: error exit"
    else
        test_fail "Invalid IP override returned exit 0: $out"
    fi

    rm -rf "$MOCK_DIR"
}

################################################################################
# Performance Tests
################################################################################

test_execution_time() {
    test_header "Check performance"
    
    local start_time
    local end_time
    local execution_time
    
    start_time=$(date +%s%N)
    bash -c 'source ./dyndns.sh' 2>/dev/null
    end_time=$(date +%s%N)
    
    execution_time=$(( (end_time - start_time) / 1000000 ))  # milliseconds
    
    if [[ $execution_time -lt 1000 ]]; then
        test_pass "Script load time under 1 second ($execution_time ms)"
    else
        test_info "Script load time: $execution_time ms"
    fi
}

################################################################################
# Main Test Runner
################################################################################

main() {
    echo -e "${BLUE}"
    cat << 'EOF'
╔═══════════════════════════════════════════╗
║   Hetzner DynDNS - Test Suite               ║
╚═══════════════════════════════════════════╝
EOF
    echo -e "${NC}"
    
    # Check we are in the right directory
    if [[ ! -f "dyndns.sh" ]]; then
        echo -e "${RED}Error: dyndns.sh not found${NC}"
        echo "Please run this script from the directory containing dyndns.sh"
        exit 1
    fi
    
    # Run all tests
    test_prerequisites || exit 1
    test_script_exists
    test_script_executable
    test_script_syntax
    test_help_output
    test_environment_variables
    test_api_connectivity
    test_ipv4_detection
    test_ipv6_detection
    test_config_example
    test_readme
    test_no_token_error
    test_help_flag
    test_mock_api
    test_execution_time
    
    # Show summary
    summary
}

# Run tests
main "$@"
