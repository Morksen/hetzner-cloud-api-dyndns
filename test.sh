#!/bin/bash

################################################################################
# Testscript für Hetzner DynDNS
# 
# Führe verschiedene Tests durch, um sicherzustellen dass dyndns.sh
# richtig konfiguriert und funktioniert.
################################################################################

set -o pipefail

readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m'

# Zähler für Tests
tests_total=0
tests_passed=0
tests_failed=0

################################################################################
# Hilfsfunktionen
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
    echo -e "\n${BLUE}=== Testergebnis ===${NC}"
    echo -e "Gesamt: ${YELLOW}$tests_total${NC}"
    echo -e "Bestanden: ${GREEN}$tests_passed${NC}"
    echo -e "Fehlgeschlagen: ${RED}$tests_failed${NC}"
    
    if [[ $tests_failed -eq 0 ]] && [[ $tests_total -gt 0 ]]; then
        echo -e "\n${GREEN}✓ Alle Tests bestanden!${NC}"
        return 0
    else
        echo -e "\n${RED}✗ Einige Tests sind fehlgeschlagen${NC}"
        return 1
    fi
}

################################################################################
# Prerequisite Tests
################################################################################

test_prerequisites() {
    test_header "Voraussetzungen überprüfen"
    
    # curl
    if command -v curl &> /dev/null; then
        test_pass "curl ist installiert"
    else
        test_fail "curl ist NICHT installiert"
        return 1
    fi
    
    # jq
    if command -v jq &> /dev/null; then
        test_pass "jq ist installiert"
    else
        test_fail "jq ist NICHT installiert"
        return 1
    fi
    
    # bash
    if [[ ${BASH_VERSINFO[0]} -ge 4 ]]; then
        test_pass "Bash 4.0+ ist installiert (Version ${BASH_VERSION})"
    else
        test_fail "Bash 4.0+ erforderlich (aktuelle Version ${BASH_VERSION})"
        return 1
    fi
}

################################################################################
# Script Tests
################################################################################

test_script_exists() {
    test_header "Script-Existenz überprüfen"
    
    if [[ -f "./dyndns.sh" ]]; then
        test_pass "dyndns.sh existiert"
    else
        test_fail "dyndns.sh nicht gefunden"
        return 1
    fi
}

test_script_executable() {
    test_header "Script-Berechtigungen überprüfen"
    
    if [[ -x "./dyndns.sh" ]]; then
        test_pass "dyndns.sh ist ausführbar"
    else
        test_fail "dyndns.sh ist NICHT ausführbar"
        test_info "Führe aus: chmod +x dyndns.sh"
    fi
}

test_script_syntax() {
    test_header "Bash-Syntax überprüfen"
    
    if bash -n ./dyndns.sh 2>/dev/null; then
        test_pass "dyndns.sh hat korrekte Bash-Syntax"
    else
        test_fail "dyndns.sh hat Syntax-Fehler"
        bash -n ./dyndns.sh
    fi
}

test_help_output() {
    test_header "Help-Ausgabe überprüfen"
    
    local help_output
    help_output=$("./dyndns.sh" -h 2>&1)
    
    if echo "$help_output" | grep -q "VERWENDUNG"; then
        test_pass "Help-Text enthält 'VERWENDUNG'"
    else
        test_fail "Help-Text fehlerhaft"
    fi
    
    if echo "$help_output" | grep -q "ERFORDERLICHE PARAMETER"; then
        test_pass "Help-Text enthält 'ERFORDERLICHE PARAMETER'"
    else
        test_fail "Help-Text fehlerhaft"
    fi
    
    if echo "$help_output" | grep -q "BEISPIELE"; then
        test_pass "Help-Text enthält 'BEISPIELE'"
    else
        test_fail "Help-Text fehlerhaft"
    fi
}

################################################################################
# Konfiguration Tests
################################################################################

test_environment_variables() {
    test_header "Umgebungsvariablen-Unterstützung"
    
    if grep -q "HETZNER_AUTH_API_TOKEN" dyndns.sh; then
        test_pass "HETZNER_AUTH_API_TOKEN wird unterstützt"
    else
        test_fail "HETZNER_AUTH_API_TOKEN wird NICHT unterstützt"
    fi
    
    if grep -q "HETZNER_ZONE_NAME" dyndns.sh; then
        test_pass "HETZNER_ZONE_NAME wird unterstützt"
    else
        test_fail "HETZNER_ZONE_NAME wird NICHT unterstützt"
    fi
    
    if grep -q "HETZNER_ZONE_ID" dyndns.sh; then
        test_pass "HETZNER_ZONE_ID wird unterstützt"
    else
        test_fail "HETZNER_ZONE_ID wird NICHT unterstützt"
    fi
    
    if grep -q "HETZNER_RECORD_NAME" dyndns.sh; then
        test_pass "HETZNER_RECORD_NAME wird unterstützt"
    else
        test_fail "HETZNER_RECORD_NAME wird NICHT unterstützt"
    fi
}

################################################################################
# API Tests
################################################################################

test_api_connectivity() {
    test_header "API-Erreichbarkeit überprüfen"
    
    if curl -s "https://api.hetzner.cloud/v1/zones" \
        -H "Authorization: Bearer invalid-token" | jq . > /dev/null 2>&1; then
        test_pass "Hetzner API ist erreichbar"
    else
        test_fail "Hetzner API ist NICHT erreichbar"
    fi
}

test_ipv4_detection() {
    test_header "IPv4-Erkennung testen"
    
    local ipv4
    ipv4=$(curl -s "https://api.ipify.org?format=text" 2>/dev/null)
    
    if [[ $ipv4 =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        test_pass "Öffentliche IPv4 erkannt: $ipv4"
    else
        test_fail "Konnte öffentliche IPv4 nicht ermitteln"
    fi
}

test_ipv6_detection() {
    test_header "IPv6-Erkennung testen"
    
    local ipv6
    ipv6=$(curl -s -6 "https://api6.ipify.org?format=text" 2>/dev/null)
    
    if [[ -n "$ipv6" ]] && [[ "$ipv6" =~ ^[0-9a-fA-F:]+$ ]]; then
        test_pass "Öffentliche IPv6 erkannt: $ipv6"
    else
        test_skip "IPv6 ist auf diesem System nicht verfügbar"
    fi
}

################################################################################
# Konfigurationsdatei-Tests
################################################################################

test_config_example() {
    test_header "Config-Beispiele überprüfen"
    
    if [[ -f "config-examples.sh" ]]; then
        test_pass "config-examples.sh existiert"
        
        if bash -n config-examples.sh 2>/dev/null; then
            test_pass "config-examples.sh hat korrekte Syntax"
        else
            test_fail "config-examples.sh hat Syntax-Fehler"
        fi
    else
        test_fail "config-examples.sh nicht gefunden"
    fi
}

test_readme() {
    test_header "Dokumentation überprüfen"
    
    if [[ -f "README.md" ]]; then
        test_pass "README.md existiert"
        
        if grep -q "Installation" README.md; then
            test_pass "README enthält 'Installation'"
        else
            test_fail "README fehlt 'Installation'-Sektion"
        fi
        
        if grep -q "Beispiele" README.md; then
            test_pass "README enthält 'Beispiele'"
        else
            test_fail "README fehlt 'Beispiele'-Sektion"
        fi
        
        if grep -q "Cron" README.md; then
            test_pass "README enthält 'Cron'-Information"
        else
            test_fail "README fehlt 'Cron'-Information"
        fi
    else
        test_fail "README.md nicht gefunden"
    fi
}

################################################################################
# Integration Tests
################################################################################

test_no_token_error() {
    test_header "Fehlerbehandlung: Fehlender API-Token"
    
    local output
    output=$("./dyndns.sh" -Z "example.com" -n "dyn" 2>&1)
    
    if echo "$output" | grep -q "HETZNER_AUTH_API_TOKEN"; then
        test_pass "Script gibt aussagekräftige Fehlermeldung aus"
    else
        test_fail "Fehlermeldung nicht aussagekräftig"
    fi
}

test_help_flag() {
    test_header "Help-Flag testen"
    
    local exit_code
    "./dyndns.sh" -h > /dev/null 2>&1
    exit_code=$?
    
    if [[ $exit_code -eq 0 ]]; then
        test_pass "Help-Flag (-h) funktioniert korrekt"
    else
        test_fail "Help-Flag (-h) gibt Fehler zurück"
    fi
}

################################################################################
# Mock-API Tests (lokaler Stub, kein Netzwerk/Token nötig, benötigt python3)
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
    test_header "Mock-API: Create, Update, No-Change, Fehlerfälle"

    if ! command -v python3 &> /dev/null; then
        test_skip "python3 nicht verfügbar, Mock-Tests übersprungen"
        return 0
    fi

    MOCK_DIR=$(mktemp -d)
    write_mock_server

    # Create (404 -> POST /rrsets)
    run_mock create -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && mock_log_has '^POST /zones/1/rrsets \{.*"name":"dyn".*"192.0.2.1"'; then
        test_pass "Create: Record fehlt (404) -> POST /rrsets, Exit 0"
    else
        test_fail "Create fehlerhaft (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Update in place
    run_mock update -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && mock_log_has '^POST /zones/1/rrsets/dyn/A/actions/set_records \{"records":\[\{"value":"192.0.2.1"\}\]\}' \
        && ! mock_log_has '^DELETE|^PUT' && ! mock_log_has 'change_ttl'; then
        test_pass "Update: set_records, kein DELETE/PUT, keine TTL-Änderung bei gleicher TTL"
    else
        test_fail "Update fehlerhaft (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Update mit geänderter TTL
    run_mock ttl -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && mock_log_has 'actions/set_records' && mock_log_has 'actions/change_ttl \{"ttl":60\}'; then
        test_pass "Update: change_ttl nur bei abweichender TTL"
    else
        test_fail "TTL-Update fehlerhaft (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # No change
    run_mock nochange -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && echo "$MOCK_OUT" | grep -q "keine Aktualisierung" && ! mock_log_has '^(POST|PUT|DELETE)'; then
        test_pass "No-Change: keine schreibenden Requests, Exit 0"
    else
        test_fail "No-Change fehlerhaft (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Mehrere Records -> auf einen Wert setzen
    run_mock multi -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && echo "$MOCK_OUT" | grep -q "WARN" && mock_log_has 'actions/set_records'; then
        test_pass "Multi-Record: Warnung und set_records auf einen Wert"
    else
        test_fail "Multi-Record fehlerhaft (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # 429 -> ein Retry, dann Erfolg
    run_mock retry429 -Z example.com -n dyn
    if [[ $MOCK_RC -eq 0 ]] && [[ $(grep -c '^GET /zones/1/rrsets/dyn/A' "$MOCK_DIR/req.log") -eq 2 ]]; then
        test_pass "HTTP 429: ein Retry, danach Erfolg"
    else
        test_fail "429-Retry fehlerhaft (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # 5xx -> ein Retry, dann Fehler (und kein Create-Versuch)
    run_mock server_error -Z example.com -n dyn
    if [[ $MOCK_RC -ne 0 ]] && [[ $(grep -c '^GET /zones/1/rrsets/dyn/A' "$MOCK_DIR/req.log") -eq 2 ]] \
        && ! mock_log_has '^POST' && echo "$MOCK_OUT" | grep -q "HTTP 500"; then
        test_pass "HTTP 5xx: ein Retry, dann Fehler-Exit, kein versehentliches Create"
    else
        test_fail "5xx-Verhalten fehlerhaft (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Action endet mit error
    run_mock action_error -Z example.com -n dyn
    if [[ $MOCK_RC -ne 0 ]] && echo "$MOCK_OUT" | grep -q "action_failed"; then
        test_pass "Action-Fehler führt zu Fehler-Exit"
    else
        test_fail "Action-Fehler nicht erkannt (rc=$MOCK_RC): $MOCK_OUT"
    fi

    # Ungültige Zone
    run_mock zone404 -z 999 -n dyn
    if [[ $MOCK_RC -ne 0 ]]; then
        test_pass "Ungültige Zone: Fehler-Exit"
    else
        test_fail "Ungültige Zone ergab Exit 0"
    fi

    # Ungültige TTL
    run_mock update -Z example.com -n dyn -t abc
    if [[ $MOCK_RC -ne 0 ]]; then
        test_pass "Ungültige TTL: Fehler-Exit"
    else
        test_fail "Ungültige TTL ergab Exit 0"
    fi

    # Ungültiger IP-Override (scheitert vor jedem API-Zugriff)
    local out
    out=$(NO_COLOR=1 HETZNER_AUTH_API_TOKEN="dummy-token" HETZNER_IP_OVERRIDE="999.1.1.1" \
        HETZNER_API_ENDPOINT="http://127.0.0.1:1" ./dyndns.sh -z 1 -n dyn 2>&1)
    if [[ $? -ne 0 ]]; then
        test_pass "Ungültiger HETZNER_IP_OVERRIDE: Fehler-Exit"
    else
        test_fail "Ungültiger IP-Override ergab Exit 0: $out"
    fi

    rm -rf "$MOCK_DIR"
}

################################################################################
# Performance Tests
################################################################################

test_execution_time() {
    test_header "Performance überprüfen"
    
    local start_time
    local end_time
    local execution_time
    
    start_time=$(date +%s%N)
    bash -c 'source ./dyndns.sh' 2>/dev/null
    end_time=$(date +%s%N)
    
    execution_time=$(( (end_time - start_time) / 1000000 ))  # Millisekunden
    
    if [[ $execution_time -lt 1000 ]]; then
        test_pass "Script-Laden dauert weniger als 1 Sekunde ($execution_time ms)"
    else
        test_info "Script-Laden dauert $execution_time ms"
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
    
    # Überprüfe ob wir im richtigen Verzeichnis sind
    if [[ ! -f "dyndns.sh" ]]; then
        echo -e "${RED}Fehler: dyndns.sh nicht gefunden${NC}"
        echo "Bitte führe dieses Script im Verzeichnis mit dyndns.sh aus"
        exit 1
    fi
    
    # Führe alle Tests aus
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
    
    # Zeige Zusammenfassung
    summary
}

# Starte Tests
main "$@"
