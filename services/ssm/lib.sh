#!/usr/bin/env bash
#=============================================================
# lib.sh - SSM Parameter Store Library Functions
#=============================================================

set -euo pipefail

# Load dependencies
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "${BASE_DIR}/common/logger.sh"
source "${BASE_DIR}/common/utils.sh"

#=============================================================
# Parameter Validation Functions
#=============================================================

# Validate parameter name format
validate_parameter_name() {
    local name="${1:-}"

    if [[ -z "$name" ]]; then
        log_error "Parameter name cannot be empty"
        return 1
    fi

    # Parameter names must start with / and follow AWS naming conventions
    if [[ ! "$name" =~ ^/ ]]; then
        log_error "Parameter name must start with '/'"
        return 1
    fi

    # Check length (max 2048 characters)
    if [[ ${#name} -gt 2048 ]]; then
        log_error "Parameter name too long (max 2048 characters)"
        return 1
    fi

    # Check for invalid characters
    if [[ "$name" =~ [^a-zA-Z0-9_./:-] ]]; then
        log_error "Parameter name contains invalid characters. Only alphanumeric, underscore, period, hyphen, colon, and forward slash are allowed"
        return 1
    fi

    return 0
}

# Validate parameter type
validate_parameter_type() {
    local type="${1:-}"

    case "$type" in
        "String"|"StringList"|"SecureString")
            return 0
            ;;
        "")
            log_error "Parameter type cannot be empty"
            return 1
            ;;
        *)
            log_error "Invalid parameter type: $type. Must be one of: String, StringList, SecureString"
            return 1
            ;;
    esac
}

# Validate parameter path
validate_parameter_path() {
    local path="${1:-}"

    if [[ -z "$path" ]]; then
        log_error "Parameter path cannot be empty"
        return 1
    fi

    # Path must start with /
    if [[ ! "$path" =~ ^/ ]]; then
        log_error "Parameter path must start with '/'"
        return 1
    fi

    return 0
}

#=============================================================
# Path Normalization Functions
#=============================================================

# Normalize parameter path (ensure trailing slash for directories)
normalize_parameter_path() {
    local path="${1:-}"

    # Remove trailing slash first, then add it back if needed
    path="${path%/}"

    # Add trailing slash for directory-style paths
    if [[ "$path" != "/" ]]; then
        echo "${path}/"
    else
        echo "$path"
    fi
}

# Get parameter name from full path
get_parameter_name() {
    local full_path="${1:-}"
    echo "${full_path##*/}"
}

# Get parameter directory from full path
get_parameter_directory() {
    local full_path="${1:-}"
    echo "${full_path%/*}"
}

#=============================================================
# Export Formatting Functions
#=============================================================

# Format parameters as environment variables
format_as_env() {
    local parameters="$1"

    echo "$parameters" | jq -r '
        to_entries[] |
        select(.value != null) |
        "\(.key | gsub("/"; "_") | gsub("-"; "_") | ascii_upcase)=\(.value)"
    '
}

# Format parameters as JSON
format_as_json() {
    local parameters="$1"
    echo "$parameters" | jq '.'
}

# Format parameters as YAML
format_as_yaml() {
    local parameters="$1"

    # Simple YAML conversion (requires yq or basic conversion)
    if command -v yq >/dev/null 2>&1; then
        echo "$parameters" | yq eval -P '.'
    else
        # Fallback: basic YAML format
        echo "$parameters" | jq -r '
            to_entries[] |
            select(.value != null) |
            "\(.key | gsub("/"; "_") | gsub("-"; "_")): \(.value)"
        '
    fi
}

#=============================================================
# Parameter Processing Functions
#=============================================================

# Process parameter value for display
process_parameter_value() {
    local value="${1:-}"
    local show_value="${2:-false}"

    if [[ "$show_value" == "true" ]]; then
        echo "$value"
    else
        echo "****"
    fi
}

# Auto-detect parameter type based on value
auto_detect_parameter_type() {
    local value="${1:-}"

    # Check if value looks like a secret (contains password, key, secret, token)
    if [[ "$value" =~ (password|secret|key|token|credential) ]] || \
       [[ ${#value} -gt 50 ]]; then
        echo "SecureString"
    else
        echo "String"
    fi
}

# Create parameter filter for AWS CLI
create_parameter_filter() {
    local path="${1:-}"
    local name_filter="${2:-}"

    local filters=()

    if [[ -n "$path" ]]; then
        filters+=("Name=BeginsWith,Values=$path")
    fi

    if [[ -n "$name_filter" ]]; then
        filters+=("Name=Name,Values=$name_filter")
    fi

    if [[ ${#filters[@]} -gt 0 ]]; then
        printf ",%s" "${filters[@]}"
        printf "\n"
    fi
}

#=============================================================
# Interactive Confirmation Functions
#=============================================================

# Confirm parameter overwrite
confirm_overwrite() {
    local name="${1:-}"

    log_warn "Parameter '$name' already exists."
    read -p "Do you want to overwrite it? (y/N): " -r response

    case "$response" in
        [yY][eE][sS]|[yY])
            return 0
            ;;
        *)
            log_info "Operation cancelled"
            return 1
            ;;
    esac
}

# Confirm parameter deletion
confirm_deletion() {
    local name="${1:-}"

    log_warn "This will permanently delete parameter: $name"
    read -p "Are you sure? (y/N): " -r response

    case "$response" in
        [yY][eE][sS]|[yY])
            return 0
            ;;
        *)
            log_info "Operation cancelled"
            return 1
            ;;
    esac
}

#=============================================================
# Output Processing Functions
#=============================================================

# Parse and format parameter list output
format_parameter_list() {
    local raw_output="$1"
    local show_values="${2:-false}"
    local format="${3:-table}"

    case "$format" in
        "table")
            if [[ "$show_values" == "true" ]]; then
                echo "$raw_output" | jq -r '
                    ["NAME", "TYPE", "LAST_MODIFIED", "VALUE"] as $headers |
                    $headers,
                    (map(["----", "----", "-------------", "-----"]) | .[0]),
                    (.Parameters // .[] |
                     [.Name, .Type, .LastModifiedDate, (.Value // "N/A")]) |
                    @tsv
                ' | column -t
            else
                echo "$raw_output" | jq -r '
                    ["NAME", "TYPE", "LAST_MODIFIED"] as $headers |
                    $headers,
                    (map(["----", "----", "-------------"]) | .[0]),
                    (.Parameters // .[] |
                     [.Name, .Type, .LastModifiedDate]) |
                    @tsv
                ' | column -t
            fi
            ;;
        "json")
            echo "$raw_output" | jq '.'
            ;;
        *)
            echo "$raw_output"
            ;;
    esac
}

# Format single parameter output
format_single_parameter() {
    local raw_output="$1"
    local format="${2:-key-value}"

    case "$format" in
        "key-value")
            echo "$raw_output" | jq -r '
                .Parameter |
                "Name: \(.Name)",
                "Type: \(.Type)",
                "Value: \(.Value)",
                "Version: \(.Version)",
                "LastModifiedDate: \(.LastModifiedDate)",
                "ARN: \(.ARN)"
            '
            ;;
        "json")
            echo "$raw_output" | jq '.Parameter'
            ;;
        "value-only")
            echo "$raw_output" | jq -r '.Parameter.Value'
            ;;
        *)
            echo "$raw_output"
            ;;
    esac
}

#=============================================================
# Error Handling Functions
#=============================================================

# Handle parameter not found error
handle_parameter_not_found() {
    local name="${1:-}"
    log_error "Parameter '$name' not found"
    log_info "Use 'ssm param list' to see available parameters"
    return 1
}

# Handle access denied error
handle_access_denied() {
    local operation="${1:-}"
    log_error "Access denied for $operation operation"
    log_info "Check your IAM permissions for SSM operations"
    return 1
}

# Handle parameter limit exceeded
handle_parameter_limit_exceeded() {
    log_error "Parameter Store limit exceeded"
    log_info "Consider deleting unused parameters or contact AWS support"
    return 1
}
