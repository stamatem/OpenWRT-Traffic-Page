#!/bin/busybox sh

FORCE=0
[ "$1" = "force" ] && FORCE=1

TMP_BASE="/tmp/trafficpage"

# uhttpd serves this directory as /data/.
WEB_BASE="/www/data"

mkdir -p "$TMP_BASE" "$WEB_BASE"

BUFFER="$TMP_BASE/traffic-buffer.json"
TMP="$TMP_BASE/traffic-buffer.json.tmp"

WEB_TOTALS_JSON="$WEB_BASE/traffic-totals.json"
WEB_TOTALS_TMP="$TMP_BASE/traffic-totals.json.tmp"

# Persistent safety backup: written at most once every 10 minutes.
BACKUP_DIR="/etc/trafficpage"
BACKUP_JSON="$BACKUP_DIR/traffic-totals-backup.json"
BACKUP_TMP="$BACKUP_DIR/traffic-totals-backup.json.tmp"
BACKUP_LAST="$BACKUP_DIR/traffic-totals-backup.last"
BACKUP_INTERVAL=3600

LOCK="$TMP_BASE/traffic.lock"
LAST_WRITE="$TMP_BASE/last_write"

INTERVAL=30
MAX_SIZE=131072

respond() {
    printf "Content-Type: application/json\r\n"
    printf "\r\n"
    printf "%s" "$1"
}

read_post_data() {
    if [ -n "$CONTENT_LENGTH" ]; then
        POST_DATA=$(dd bs=1 count="$CONTENT_LENGTH" 2>/dev/null)
    elif [ -t 0 ]; then
        POST_DATA=""
    else
        POST_DATA=$(cat)
    fi
}

extract_rows() {
    # Input format:
    # {"ts_ms":...,"devices":[{"mac":"...","wan_rx_bytes":...,"wan_tx_bytes":...,"last_online_ts":...}]}
    # Emits: mac<TAB>wan_rx<TAB>wan_tx<TAB>last_online_ts
    awk '
        function find_num(s, key,    p, rest, c, i, ch, out) {
            p = index(s, "\"" key "\"")
            if (!p) return 0
            rest = substr(s, p + length(key) + 2)
            c = index(rest, ":")
            if (!c) return 0
            rest = substr(rest, c + 1)
            out = ""
            for (i = 1; i <= length(rest); i++) {
                ch = substr(rest, i, 1)
                if (ch ~ /[0-9]/) out = out ch
                else if (out != "") break
            }
            if (out == "") return 0
            return out + 0
        }

        function emit(rec,    m, mac, wan_rx, wan_tx, last_online_ts) {
            m = match(rec, /[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]/)
            if (!m) return
            mac = tolower(substr(rec, RSTART, RLENGTH))
            wan_rx = find_num(rec, "wan_rx_bytes")
            wan_tx = find_num(rec, "wan_tx_bytes")
            last_online_ts = find_num(rec, "last_online_ts")
            printf "%s\t%.0f\t%.0f\t%.0f\n", mac, wan_rx, wan_tx, last_online_ts
        }

        { json = json $0 }

        END {
            gsub(/[ \t\r\n]+/, "", json)
            rest = json
            while (match(rest, /\{[^{}]*"mac":"[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]"[^{}]*\}/)) {
                emit(substr(rest, RSTART, RLENGTH))
                rest = substr(rest, RSTART + RLENGTH)
            }
        }
    '
}

extract_saved_rows() {
    # Reads either the old full schema or the new WAN-only schema.
    # Emits: mac<TAB>last_wan_rx<TAB>last_wan_tx<TAB>wan_rx<TAB>wan_tx<TAB>updated<TAB>last_online_ts
    awk '
        function find_num(s, key,    p, rest, c, i, ch, out) {
            p = index(s, "\"" key "\"")
            if (!p) return 0
            rest = substr(s, p + length(key) + 2)
            c = index(rest, ":")
            if (!c) return 0
            rest = substr(rest, c + 1)
            out = ""
            for (i = 1; i <= length(rest); i++) {
                ch = substr(rest, i, 1)
                if (ch ~ /[0-9]/) out = out ch
                else if (out != "") break
            }
            if (out == "") return 0
            return out + 0
        }

        function emit(rec,    m, mac) {
            m = match(rec, /[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]/)
            if (!m) return
            mac = tolower(substr(rec, RSTART, RLENGTH))
            printf "%s\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\n", \
                mac, \
                find_num(rec, "last_wan_rx_bytes"), \
                find_num(rec, "last_wan_tx_bytes"), \
                find_num(rec, "wan_rx_bytes"), \
                find_num(rec, "wan_tx_bytes"), \
                find_num(rec, "updated"), \
                find_num(rec, "last_online_ts")
        }

        { json = json $0 }

        END {
            gsub(/[ \t\r\n]+/, "", json)
            rest = json
            while (match(rest, /\{[^{}]*"mac":"[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]"[^{}]*\}/)) {
                emit(substr(rest, RSTART, RLENGTH))
                rest = substr(rest, RSTART + RLENGTH)
            }
        }
    '
}

read_post_data

[ -n "$POST_DATA" ] || {
    respond '{"status":"empty"}'
    exit 0
}

SIZE=$(printf "%s" "$POST_DATA" | wc -c)

[ "$SIZE" -le "$MAX_SIZE" ] || {
    respond '{"status":"too_large"}'
    exit 1
}

printf "%s" "$POST_DATA" | jsonfilter -e '@' >/dev/null 2>&1 || {
    respond '{"status":"invalid_json"}'
    exit 1
}

NOW=$(date +%s)
LAST=$(cat "$LAST_WRITE" 2>/dev/null || echo 0)

echo "$LAST" | grep -Eq '^[0-9]+$' || LAST=0

if [ "$FORCE" != "1" ] && [ $((NOW - LAST)) -lt $INTERVAL ]; then
    respond '{"status":"throttled"}'
    exit 0
fi

if [ -d "$LOCK" ]; then
    AGE=$(( $(date +%s) - $(stat -c %Y "$LOCK" 2>/dev/null || echo 0) ))
    [ "$AGE" -gt 30 ] && rm -rf "$LOCK"
fi

if ! mkdir "$LOCK" 2>/dev/null; then
    respond '{"status":"busy"}'
    exit 0
fi

cleanup() {
    rm -rf "$LOCK"
    rm -f "$TMP" "$WEB_TOTALS_TMP"
}
trap cleanup EXIT INT TERM

# Validate the primary totals before using it. If it is missing or damaged,
# recover the complete accumulator state (including last_* counter baselines)
# from the last known-good persistent backup.
valid_totals_file() {
    [ -s "$1" ] || return 1
    jq -e 'type == "object" and (.devices | type == "array")' "$1" >/dev/null 2>&1
}

PRIMARY_EXISTS=0
[ -e "$WEB_TOTALS_JSON" ] && PRIMARY_EXISTS=1

if ! valid_totals_file "$WEB_TOTALS_JSON"; then
    if valid_totals_file "$BACKUP_JSON"; then
        mkdir -p "$WEB_BASE"
        if ! cp "$BACKUP_JSON" "$WEB_TOTALS_TMP" ||
           ! valid_totals_file "$WEB_TOTALS_TMP" ||
           ! mv "$WEB_TOTALS_TMP" "$WEB_TOTALS_JSON"; then
            respond '{"status":"recovery_failed"}'
            exit 1
        fi
    elif [ "$PRIMARY_EXISTS" = "1" ] || [ -e "$BACKUP_JSON" ]; then
        respond '{"status":"totals_invalid_no_backup"}'
        exit 1
    fi
fi

printf "%s" "$POST_DATA" > "$TMP" || {
    respond '{"status":"write_failed"}'
    exit 1
}

mv "$TMP" "$BUFFER" || {
    respond '{"status":"move_failed"}'
    exit 1
}

ROWS=$(printf "%s" "$POST_DATA" | extract_rows)

if [ -z "$ROWS" ]; then
    echo "$NOW" > "$LAST_WRITE"
    respond '{"status":"flushed","accumulator":"no_devices"}'
    exit 0
fi

{
    [ -f "$WEB_TOTALS_JSON" ] && extract_saved_rows < "$WEB_TOTALS_JSON"
    printf "%s\n" "$ROWS" | awk -F '\t' '{ print "NEW\t" $1 "\t" $2 "\t" $3 "\t" $4 }'
} | awk -F '	' -v now="$NOW" '
    function num(v) {
        if (v ~ /^[0-9]+$/) return v + 0
        return 0
    }

    function delta(new_value, old_value,    d) {
        d = new_value - old_value
        if (d < 0) d = new_value
        return d
    }

    function out(v) {
        return sprintf("%.0f", v + 0)
    }

    function print_device(mac,    wan_bytes, last_wan_bytes) {
        wan_bytes = (acc_wan_rx[mac] + 0) + (acc_wan_tx[mac] + 0)
        last_wan_bytes = (last_wan_rx[mac] + 0) + (last_wan_tx[mac] + 0)

        if (!first_json) printf ","
        first_json = 0

        printf "\n    {"
        printf "\"mac\":\"%s\",", mac
        printf "\"wan_rx_bytes\":%s,", out(acc_wan_rx[mac])
        printf "\"wan_tx_bytes\":%s,", out(acc_wan_tx[mac])
        printf "\"wan_bytes\":%s,", out(wan_bytes)
        printf "\"last_wan_rx_bytes\":%s,", out(last_wan_rx[mac])
        printf "\"last_wan_tx_bytes\":%s,", out(last_wan_tx[mac])
        printf "\"last_wan_bytes\":%s,", out(last_wan_bytes)
        printf "\"updated\":%s,", out(updated[mac])
        printf "\"last_online_ts\":%s", out(last_online_ts[mac])
        printf "}"
    }

    $1 == "NEW" {
        mac = $2
        new_wan_rx[mac] = num($3)
        new_wan_tx[mac] = num($4)
        new_last_online_ts[mac] = num($5)
        seen_new[mac] = 1
        next
    }

    NF >= 6 {
        mac = $1
        last_wan_rx[mac] = num($2)
        last_wan_tx[mac] = num($3)
        acc_wan_rx[mac] = num($4)
        acc_wan_tx[mac] = num($5)
        updated[mac] = num($6)
        last_online_ts[mac] = num($7)
        order[++count] = mac
        known[mac] = 1
        next
    }

    END {
        for (mac in seen_new) {
            if (!known[mac]) {
                order[++count] = mac
                known[mac] = 1
            }

            acc_wan_rx[mac] += delta(new_wan_rx[mac], last_wan_rx[mac])
            acc_wan_tx[mac] += delta(new_wan_tx[mac], last_wan_tx[mac])
            last_wan_rx[mac] = new_wan_rx[mac]
            last_wan_tx[mac] = new_wan_tx[mac]
            updated[mac] = now

            # Keep the newest valid last-online timestamp. If the incoming
            # buffer omits it (or supplies zero), retain the saved value.
            if (new_last_online_ts[mac] > last_online_ts[mac]) {
                last_online_ts[mac] = new_last_online_ts[mac]
            }
        }

        printf "{\n  \"ts_s\": %s,\n  \"devices\": [", now
        first_json = 1

        for (i = 1; i <= count; i++) {
            mac = order[i]
            if (!printed[mac]) {
                printed[mac] = 1
                print_device(mac)
            }
        }

        printf "\n  ]\n}\n"
    }
' > "$WEB_TOTALS_TMP" || {
    respond '{"status":"accumulator_failed"}'
    exit 1
}

mv "$WEB_TOTALS_TMP" "$WEB_TOTALS_JSON" || {
    respond '{"status":"accumulator_move_failed"}'
    exit 1
}

# Keep the primary accounting file current, but write the NAND-resident backup
# no more than once per 600 seconds. A missing/invalid backup is repaired
# immediately. The backup is replaced atomically only after validation.
BACKUP_DUE=0
if ! valid_totals_file "$BACKUP_JSON"; then
    BACKUP_DUE=1
else
    BACKUP_TIME=$(cat "$BACKUP_LAST" 2>/dev/null || echo 0)
    echo "$BACKUP_TIME" | grep -Eq '^[0-9]+$' || BACKUP_TIME=0
    [ $((NOW - BACKUP_TIME)) -ge "$BACKUP_INTERVAL" ] && BACKUP_DUE=1
fi

if [ "$BACKUP_DUE" = "1" ]; then
    if mkdir -p "$BACKUP_DIR" &&
       cp "$WEB_TOTALS_JSON" "$BACKUP_TMP" &&
       valid_totals_file "$BACKUP_TMP" &&
       mv "$BACKUP_TMP" "$BACKUP_JSON"; then

        BACKUP_TIME_TMP="$BACKUP_LAST.tmp"

        if ! printf '%s\n' "$NOW" > "$BACKUP_TIME_TMP" ||
           ! mv "$BACKUP_TIME_TMP" "$BACKUP_LAST"; then
            rm -f "$BACKUP_TIME_TMP"
        fi
    else
        rm -f "$BACKUP_TMP"
    fi
fi

echo "$NOW" > "$LAST_WRITE"

respond '{"status":"flushed","accumulator":"updated"}'
exit 0
