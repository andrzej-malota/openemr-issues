#!/bin/bash

user="$1"
password="$2"
database="$3"
log_backup_dir="$4"
host="$5"
port="$6"
failed_auth_alert_threshold="${BACKUPLOG_FAILED_AUTH_ALERT_THRESHOLD:-25}"
review_report_file="${log_backup_dir%.sql}_review.txt"

mysql() {
    command mysql "--user=${user}" \
                  "--password=${password}" \
                  "--host=${host}" \
                  "--port=${port}" \
                  "--database=${database}" \
                  "$@"
}

write_review_report() {
    local generated_at
    local failed_auth_events
    local successful_logins
    local logout_failures
    local api_requests
    local api_patients

    generated_at="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    failed_auth_events="$(mysql -Nse "SELECT COUNT(*) FROM log_backup WHERE success = 0 AND event IN ('login', 'auth', 'logout', 'password')")"
    successful_logins="$(mysql -Nse "SELECT COUNT(*) FROM log_backup WHERE success = 1 AND event IN ('login', 'auth')")"
    logout_failures="$(mysql -Nse "SELECT COUNT(*) FROM log_backup WHERE success = 0 AND event = 'logout'")"
    api_requests="$(mysql -Nse 'SELECT COUNT(*) FROM api_log_backup')"
    api_patients="$(mysql -Nse 'SELECT COUNT(DISTINCT patient_id) FROM api_log_backup WHERE patient_id IS NOT NULL AND patient_id != 0')"

    cat > "${review_report_file}" <<EOF
generated_at_utc=${generated_at}
source_dump=${log_backup_dir}
failed_auth_events=${failed_auth_events}
successful_login_events=${successful_logins}
logout_failures=${logout_failures}
api_requests=${api_requests}
distinct_api_patients=${api_patients}
failed_auth_alert_threshold=${failed_auth_alert_threshold}
EOF

    if [ "${failed_auth_events}" -ge "${failed_auth_alert_threshold}" ]; then
        echo "ALERT: failed authentication activity reached ${failed_auth_events} events in rotated logs; review ${review_report_file}" >&2
    fi
}

# Create temp tables as that of Eventlog and log_comment_encrypt and api_log
mysql -e 'create table if not exists log_comment_encrypt_new like log_comment_encrypt'
mysql -e 'create table if not exists log_new like log'
mysql -e 'create table if not exists api_log_new like api_log'

# Rename the existing  tables to backup & New tables to Event tables
mysql -e 'rename table log_comment_encrypt to log_comment_encrypt_backup,log_comment_encrypt_new to log_comment_encrypt'
mysql -e 'rename table log to log_backup,log_new to log'
mysql -e 'rename table api_log to api_log_backup,api_log_new to api_log'

# Dump the Backup tables
if mysqldump "--user=${user}" \
             "--password=${password}" \
             "--host=${host}" \
             "--port=${port}" \
             --opt \
             --quote-names \
             "--result-file=${log_backup_dir}" \
             "$3" \
             --tables log_comment_encrypt_backup log_backup api_log_backup; then

    write_review_report

    # After Successful dumping, drop the Backup tables
    mysql -e 'drop table if exists log_comment_encrypt_backup'
    mysql -e 'drop table if exists log_backup'
    mysql -e 'drop table if exists api_log_backup'
else

    # If dumping fails, then restore the previous state
    mysql -e 'drop table if exists log_comment_encrypt'
    mysql -e 'rename table log_comment_encrypt_backup to log_comment_encrypt'
    mysql -e 'drop table if exists log'
    mysql -e 'rename table log_backup to log'
    mysql -e 'drop table if exists api_log'
    mysql -e 'rename table api_log_backup to api_log'
fi
