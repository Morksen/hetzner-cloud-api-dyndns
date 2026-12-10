#!/bin/bash

################################################################################
# Hetzner DNS DynDNS Update Script
# Moderne Version für die aktuelle Hetzner DNS API (v1)
# 
# Unterstützt sowohl Zone-Name als auch Zone-ID und aktualisiert DNS-Records
# automatisch nur wenn sich die IP-Adresse ändert.
#
# Kompatibel mit allen Legacy Environment-Variablen:
# - HETZNER_AUTH_API_TOKEN
# - HETZNER_ZONE_NAME oder HETZNER_ZONE_ID
# - HETZNER_RECORD_NAME
# - HETZNER_RECORD_TTL (default: 60)
# - HETZNER_RECORD_TYPE (default: A)
# - HETZNER_IP_OVERRIDE (optional: feste IP statt Web-Ermittlung)
#
# API Dokumentation: https://docs.hetzner.cloud/reference/cloud#tag/zones
################################################################################

set -o pipefail

# Konstanten
readonly API_ENDPOINT="${HETZNER_API_ENDPOINT:-https://api.hetzner.cloud/v1}"
# Timeouts für alle curl-Aufrufe (Sekunden)
readonly CURL_TIMEOUTS=(--connect-timeout 5 --max-time 15)
# Pause vor dem einmaligen Retry bei HTTP 429/5xx
readonly RETRY_DELAY=2
# Obergrenze und Intervall beim Warten auf asynchrone Actions (Sekunden)
readonly ACTION_TIMEOUT=60
readonly ACTION_POLL_INTERVAL=2
readonly SCRIPT_NAME="$(basename "$0")"

# Globale Variablen
auth_api_token="${HETZNER_AUTH_API_TOKEN:-}"
zone_id="${HETZNER_ZONE_ID:-}"
zone_name="${HETZNER_ZONE_NAME:-}"
record_id="${HETZNER_RECORD_ID:-}"
record_name="${HETZNER_RECORD_NAME:-}"
record_ttl="${HETZNER_RECORD_TTL:-60}"
record_type="${HETZNER_RECORD_TYPE:-A}"
verbose="${HETZNER_VERBOSE:-false}"
force_colors="false"

# Farben werden später initialisiert nach Argument Parsing

################################################################################
# Hilfsfunktionen
################################################################################

# Logging mit Zeitstempel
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

# Hilfsfunktion für API-Aufrufe
# Rückgabe: 0 = 2xx (Body auf stdout), 4 = HTTP 404 (nur wenn allow_404=true),
#           1 = Fehler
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
    
    log DEBUG "API-Anfrage: $method $endpoint"
    if [[ -n "$data" ]]; then
        # Überprüfe ob JSON valide ist
        if ! echo "$data" | jq . &>/dev/null; then
            log ERROR "Ungültige JSON-Payload: $data"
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
            log ERROR "API-Aufruf fehlgeschlagen (curl Exit $curl_rc): $method $endpoint"
            return 1
        fi
        
        http_code="${raw##*$'\n'}"
        body="${raw%$'\n'*}"
        
        # Bei 429 und 5xx: ein Retry nach kurzer Pause
        if [[ $attempt -eq 1 && ( "$http_code" == "429" || "$http_code" == 5?? ) ]]; then
            log WARN "HTTP $http_code bei $method $endpoint, neuer Versuch in ${RETRY_DELAY}s"
            sleep "$RETRY_DELAY"
            continue
        fi
        break
    done
    
    log DEBUG "API-Antwort (HTTP $http_code): $body"
    
    if [[ "$http_code" == 2?? ]]; then
        echo "$body"
        return 0
    fi
    
    if [[ "$http_code" == "404" && "$allow_404" == "true" ]]; then
        return 4
    fi
    
    local error_info
    error_info=$(echo "$body" | jq -r '.error | "\(.code // "?"): \(.message // "?")"' 2>/dev/null)
    [[ -z "$error_info" ]] && error_info="${body:0:200}"
    log ERROR "API-Fehler: HTTP $http_code, $error_info ($method $endpoint)"
    return 1
}

# Validiere IPv4 (Oktette 0-255, keine führenden Nullen)
is_valid_ipv4() {
    local octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
    [[ "$1" =~ ^${octet}\.${octet}\.${octet}\.${octet}$ ]]
}

# Validiere IPv6 (grobe Prüfung)
is_valid_ipv6() {
    [[ "$1" == *:* ]] && [[ "$1" =~ ^[0-9a-fA-F:]+$ ]]
}

# Hole die öffentliche IPv4-Adresse
get_public_ipv4() {
    local ipv4

    # Methode 1: ipify (IPv4 erzwungen)
    ipv4=$(curl -s "${CURL_TIMEOUTS[@]}" -4 "https://api.ipify.org?format=text" 2>/dev/null | tr -d '[:space:]')

    if ! is_valid_ipv4 "$ipv4"; then
        # Methode 2: icanhazip (IPv4 erzwungen)
        ipv4=$(curl -s "${CURL_TIMEOUTS[@]}" -4 "https://icanhazip.com" 2>/dev/null | tr -d '[:space:]')
    fi

    if ! is_valid_ipv4 "$ipv4"; then
        log ERROR "Konnte öffentliche IPv4 nicht ermitteln"
        return 1
    fi

    echo "$ipv4"
}

# Hole die öffentliche IPv6-Adresse
get_public_ipv6() {
    local ipv6

    # Methode 1: IPv6-spezifischer Service
    ipv6=$(curl -s "${CURL_TIMEOUTS[@]}" -6 "https://api6.ipify.org?format=text" 2>/dev/null | tr -d '[:space:]')

    if ! is_valid_ipv6 "$ipv6"; then
        # Methode 2: Alternative
        ipv6=$(curl -s "${CURL_TIMEOUTS[@]}" -6 "https://icanhazip.com" 2>/dev/null | tr -d '[:space:]')
    fi

    if ! is_valid_ipv6 "$ipv6"; then
        log ERROR "Konnte öffentliche IPv6 nicht ermitteln"
        return 1
    fi

    echo "$ipv6"
}

# Ermittle die aktuelle öffentliche IP basierend auf Record-Type
get_current_ip() {
    local type="$1"
    
    # Optionaler Override (z.B. IP vom Router), überspringt die Web-Dienste
    if [[ -n "${HETZNER_IP_OVERRIDE:-}" ]]; then
        local override="$HETZNER_IP_OVERRIDE"
        case "$type" in
            A)    is_valid_ipv4 "$override" ;;
            AAAA) is_valid_ipv6 "$override" ;;
            *)    false ;;
        esac || {
            log ERROR "HETZNER_IP_OVERRIDE ist keine gültige $type-Adresse: $override"
            return 1
        }
        echo "$override"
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
            log ERROR "Unbekannter Record-Type: $type"
            return 1
            ;;
    esac
}

# URL-Encoding für Pfad-/Query-Werte ("@" für den Zone-Apex bleibt erhalten)
urlencode() {
    local encoded
    encoded=$(jq -rn --arg n "$1" '$n|@uri')
    echo "${encoded//%40/@}"
}

# Finde Zone-ID anhand Zone-Name
get_zone_id_by_name() {
    local name="$1"
    
    log DEBUG "Suche Zone-ID für Zone: $name"
    
    local response
    response=$(api_call GET "/zones?name=$(urlencode "$name")") || return 1
    
    local found_id
    found_id=$(echo "$response" | jq -r '.zones[0].id' 2>/dev/null)
    
    if [[ -z "$found_id" ]] || [[ "$found_id" == "null" ]]; then
        log ERROR "Zone nicht gefunden: $name"
        return 1
    fi
    
    echo "$found_id"
}

# Validiere Zone-ID
validate_zone_id() {
    local zone_id="$1"
    
    log DEBUG "Validiere Zone-ID: $zone_id"
    
    local response
    response=$(api_call GET "/zones/$(urlencode "$zone_id")") || return 1
    
    # Überprüfe ob die Zone-Struktur vorhanden ist
    if echo "$response" | jq -e '.zone' &>/dev/null 2>&1; then
        log DEBUG "Zone validiert: $zone_id"
        echo "$zone_id"
        return 0
    fi
    
    log DEBUG "Validierung fehlgeschlagen. API-Antwort: $response"
    return 1
}

# Hole einen spezifischen RRSet direkt (GET /zones/{id}/rrsets/{name}/{type})
# Rückgabe: 0 = gefunden (RRSet-JSON auf stdout), 1 = existiert nicht (404), 2 = Fehler
find_record() {
    local zone_id="$1"
    local record_name="$2"
    local record_type="$3"
    
    log DEBUG "Suche Record: name=$record_name, type=$record_type"
    
    local response rc
    response=$(api_call GET "/zones/$(urlencode "$zone_id")/rrsets/$(urlencode "$record_name")/$record_type" "" true)
    rc=$?
    
    if [[ $rc -eq 4 ]]; then
        log DEBUG "Record nicht gefunden: $record_name ($record_type)"
        return 1
    elif [[ $rc -ne 0 ]]; then
        return 2
    fi
    
    echo "$response" | jq -c '.rrset'
}

# Extrahiere aktuelle IP aus einem Record
extract_record_value() {
    local rrset="$1"
    
    # Der Wert eines Records ist ein Array von Records
    echo "$rrset" | jq -r '.records[0].value' 2>/dev/null
}

# Anzahl der Records im RRSet
count_record_values() {
    echo "$1" | jq -r '.records | length' 2>/dev/null
}

# Warte bis eine Action abgeschlossen ist (success/error), mit Obergrenze
wait_for_action() {
    local response="$1"
    local action_id
    action_id=$(echo "$response" | jq -r '.action.id // empty' 2>/dev/null)
    
    if [[ -z "$action_id" ]]; then
        log DEBUG "Keine Action in der Antwort, nichts abzuwarten"
        return 0
    fi
    
    local waited=0 status action
    while true; do
        action=$(api_call GET "/actions/$action_id") || return 1
        status=$(echo "$action" | jq -r '.action.status' 2>/dev/null)
        
        case "$status" in
            success)
                log DEBUG "Action $action_id erfolgreich"
                return 0
                ;;
            error)
                log ERROR "Action $action_id fehlgeschlagen: $(echo "$action" | jq -r '.action.error | "\(.code): \(.message)"' 2>/dev/null)"
                return 1
                ;;
        esac
        
        if [[ $waited -ge $ACTION_TIMEOUT ]]; then
            log ERROR "Action $action_id nicht innerhalb von ${ACTION_TIMEOUT}s abgeschlossen (Status: $status)"
            return 1
        fi
        sleep "$ACTION_POLL_INTERVAL"
        waited=$((waited + ACTION_POLL_INTERVAL))
    done
}

# Erstelle einen neuen Record
create_record() {
    local zone_id="$1"
    local record_name="$2"
    local record_type="$3"
    local record_value="$4"
    local ttl="$5"
    
    log INFO "Erstelle neuen Record: $record_name ($record_type) = $record_value"
    
    local payload
    payload=$(jq -nc --arg name "$record_name" --arg type "$record_type" \
        --arg value "$record_value" --argjson ttl "$ttl" \
        '{name: $name, type: $type, ttl: $ttl, records: [{value: $value}]}') || return 1
    
    local response
    response=$(api_call POST "/zones/$(urlencode "$zone_id")/rrsets" "$payload") || return 1
    wait_for_action "$response"
}

# Ersetze die Records eines bestehenden RRSets atomar (set_records),
# kein DELETE -> keine NXDOMAIN-Lücke
update_record() {
    local zone_id="$1"
    local record_name="$2"
    local record_type="$3"
    local record_value="$4"
    local ttl="$5"
    local current_ttl="$6"
    
    log INFO "Aktualisiere Record: $record_name ($record_type) = $record_value"
    
    local base="/zones/$(urlencode "$zone_id")/rrsets/$(urlencode "$record_name")/$record_type/actions"
    local payload response
    
    payload=$(jq -nc --arg value "$record_value" '{records: [{value: $value}]}') || return 1
    response=$(api_call POST "$base/set_records" "$payload") || return 1
    wait_for_action "$response" || return 1
    
    # TTL nur ändern, wenn sie sich tatsächlich unterscheidet
    if [[ "$current_ttl" != "$ttl" ]]; then
        log INFO "TTL ändert sich: $current_ttl -> $ttl"
        payload=$(jq -nc --argjson ttl "$ttl" '{ttl: $ttl}') || return 1
        response=$(api_call POST "$base/change_ttl" "$payload") || return 1
        wait_for_action "$response" || return 1
    fi
}

# Verhindere überlappende Läufe pro Zone+Record (benötigt flock, sonst nur Warnung)
acquire_lock() {
    if ! command -v flock &>/dev/null; then
        log WARN "flock nicht verfügbar, laufe ohne Lock"
        return 0
    fi
    
    local key="${zone_id:-$zone_name}_${record_name}_${record_type}"
    key="${key//[^A-Za-z0-9._-]/_}"
    local lock_file="${XDG_RUNTIME_DIR:-/tmp}/hetzner-dyndns-${key}.lock"
    
    if ! { exec 9>"$lock_file"; } 2>/dev/null; then
        log WARN "Lockfile $lock_file nicht schreibbar, laufe ohne Lock"
        return 0
    fi
    
    if ! flock -n 9; then
        log INFO "Anderer Lauf für $record_name ($record_type) aktiv, überspringe"
        exit 0
    fi
}

# Zeige Hilfe
show_help() {
    cat <<EOF
${BLUE}Hetzner DNS DynDNS Update Script${NC}

${YELLOW}VERWENDUNG:${NC}
  $SCRIPT_NAME [-z <Zone ID> | -Z <Zone Name>] -n <Record Name> [OPTIONS]

${YELLOW}ERFORDERLICHE PARAMETER:${NC}
  -z <Zone ID>         Zone-ID (alternativ zu -Z)
  -Z <Zone Name>       Zone-Name (alternativ zu -z), z.B. example.com
  -n <Record Name>     Name des Records, z.B. dyn oder @ für Zone-Apex

${YELLOW}OPTIONALE PARAMETER:${NC}
  -t <TTL>            Time To Live in Sekunden (default: 60)
  -T <Record Type>    Record-Type: A (IPv4) oder AAAA (IPv6) (default: A)
  -r <Record ID>      Record-ID (deprecated, wird automatisch ermittelt)
  -v                  Verbose-Modus (Debug-Ausgaben)
  -C                  Farben erzwingen (auch wenn nicht zu Terminal)
  -h                  Diese Hilfe anzeigen

${YELLOW}UMGEBUNGSVARIABLEN:${NC}
  HETZNER_AUTH_API_TOKEN    API-Token (erforderlich)
  HETZNER_ZONE_ID           Zone-ID
  HETZNER_ZONE_NAME         Zone-Name
  HETZNER_RECORD_NAME       Record-Name
  HETZNER_RECORD_TTL        TTL (default: 60)
  HETZNER_RECORD_TYPE       Record-Type (default: A)
  HETZNER_IP_OVERRIDE       Feste IP verwenden statt Web-Ermittlung (optional)
  HETZNER_VERBOSE           Verbose-Modus (true/false)
  HETZNER_API_ENDPOINT      API-Basis-URL überschreiben (z.B. für Tests)
  NO_COLOR                  Deaktiviert Farben (auch wenn Terminal)

${YELLOW}BEISPIELE:${NC}
  # Mit Zone-Name und Command-Line-Parametern
  HETZNER_AUTH_API_TOKEN='your-token' \\
    $SCRIPT_NAME -Z example.com -n dyn

  # Mit Zone-Name und IPv6
  HETZNER_AUTH_API_TOKEN='your-token' \\
    $SCRIPT_NAME -Z example.com -n dyn -T AAAA

  # Mit Zone-ID
  HETZNER_AUTH_API_TOKEN='your-token' \\
    $SCRIPT_NAME -z 98jFjsd8dh1GHasdf7a8hJG7 -n dyn

  # Nur mit Umgebungsvariablen
  export HETZNER_AUTH_API_TOKEN='your-token'
  export HETZNER_ZONE_NAME='example.com'
  export HETZNER_RECORD_NAME='dyn'
  $SCRIPT_NAME

${YELLOW}CRON-BEISPIEL:${NC}
  # Aktualisiere alle 5 Minuten
  */5 * * * * HETZNER_AUTH_API_TOKEN='your-token' /usr/local/bin/dyndns.sh -Z example.com -n dyn

${YELLOW}DOKUMENTATION:${NC}
  https://docs.hetzner.cloud/reference/cloud#tag/zones

EOF
}

################################################################################
# Hauptfunktion
################################################################################

main() {
    # Validiere erforderliche Argumente
    if [[ -z "$auth_api_token" ]]; then
        log ERROR "HETZNER_AUTH_API_TOKEN nicht gesetzt"
        exit 1
    fi
    
    if [[ -z "$record_name" ]]; then
        log ERROR "Record-Name nicht angegeben (-n)"
        show_help
        exit 1
    fi
    
    if [[ -z "$zone_id" && -z "$zone_name" ]]; then
        log ERROR "Entweder Zone-ID (-z) oder Zone-Name (-Z) erforderlich"
        show_help
        exit 1
    fi
    
    if [[ -n "$zone_id" && -n "$zone_name" ]]; then
        log WARN "Sowohl Zone-ID als auch Zone-Name angegeben, verwende Zone-ID"
    fi
    
    if ! [[ "$record_ttl" =~ ^[0-9]+$ ]]; then
        log ERROR "TTL muss eine ganze Zahl sein: $record_ttl"
        exit 1
    fi
    
    acquire_lock
    
    # Bestimme Zone-ID
    if [[ -z "$zone_id" ]]; then
        log INFO "Ermittle Zone-ID für Zone: $zone_name"
        zone_id=$(get_zone_id_by_name "$zone_name") || {
            log ERROR "Konnte Zone-ID nicht ermitteln"
            exit 1
        }
        log INFO "Zone-ID gefunden: $zone_id"
    else
        log INFO "Überprüfe Zone-ID: $zone_id"
        local validation_result
        validation_result=$(validate_zone_id "$zone_id")
        if [[ $? -ne 0 ]]; then
            log ERROR "Zone-ID ungültig oder nicht erreichbar: $zone_id"
            exit 1
        fi
        log INFO "Zone-ID ist gültig"
    fi
    
    # Ermittle aktuelle öffentliche IP
    log INFO "Ermittle aktuelle öffentliche IP ($record_type)..."
    local current_ip
    current_ip=$(get_current_ip "$record_type") || {
        log ERROR "Konnte öffentliche IP nicht ermitteln"
        exit 1
    }
    log INFO "Aktuelle IP: $current_ip"
    
    # Suche bestehenden Record
    local existing_record find_rc
    existing_record=$(find_record "$zone_id" "$record_name" "$record_type")
    find_rc=$?
    
    if [[ $find_rc -eq 2 ]]; then
        log ERROR "Konnte Record nicht abfragen"
        exit 1
    elif [[ $find_rc -eq 0 ]]; then
        # Record existiert, überprüfe ob Update nötig ist
        local existing_ip existing_count existing_ttl
        existing_ip=$(extract_record_value "$existing_record")
        existing_count=$(count_record_values "$existing_record")
        existing_ttl=$(echo "$existing_record" | jq -r '.ttl // "null"' 2>/dev/null)
        
        log INFO "Bestehender Record gefunden: $record_name ($record_type) = $existing_ip"
        
        if [[ "$existing_count" -gt 1 ]]; then
            log WARN "RRSet hat $existing_count Records, wird auf genau einen Wert gesetzt: $current_ip"
        elif [[ "$existing_ip" == "$current_ip" ]]; then
            log INFO "IP-Adresse hat sich nicht geändert, keine Aktualisierung nötig"
            exit 0
        else
            log INFO "IP-Adresse hat sich geändert: $existing_ip -> $current_ip"
        fi
        
        update_record "$zone_id" "$record_name" "$record_type" "$current_ip" "$record_ttl" "$existing_ttl" || {
            log ERROR "Konnte Record nicht aktualisieren"
            exit 1
        }
        log INFO "Record erfolgreich aktualisiert"
    else
        # Record existiert nicht, erstelle ihn
        log INFO "Record existiert nicht, erstelle neuen Record"
        create_record "$zone_id" "$record_name" "$record_type" "$current_ip" "$record_ttl" || {
            log ERROR "Konnte Record nicht erstellen"
            exit 1
        }
        log INFO "Record erfolgreich erstellt"
    fi
    
    log INFO "DynDNS-Update abgeschlossen: $record_name ($record_type) = $current_ip"
    exit 0
}

################################################################################
# Argument Parsing
################################################################################

# Erste schnelle Runde nur für Farb-Optionen
while getopts "z:Z:n:r:t:T:vCh" opt 2>/dev/null; do
    [[ $opt == "C" ]] && force_colors="true"
done

# Farben initialisieren basierend auf force_colors Flag BEVOR andere Funktionen aufgerufen werden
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

# Setze OPTIND zurück für vollständige Verarbeitung
OPTIND=1

# Hauptschleife für alle Argumente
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
            # Erzwinge Farben - setze die Variable vor den Farben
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

# Starte Hauptfunktion
main
