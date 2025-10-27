#!/usr/bin/env bash
#=============================================================
# api.sh - SSM Parameter Store API Layer
#=============================================================

set -euo pipefail

# Load dependencies
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "${BASE_DIR}/common/logger.sh"
source "${BASE_DIR}/common/utils.sh"
source "${BASE_DIR}/services/ssm/lib.sh"

#=============================================================
# Parameter List Operations
#=============================================================

# List parameters
ssm_param_list() {
    local path="${1:-}"
    local recursive="${2:-false}"
    local with_values="${3:-false}"
    local name_filter="${4:-}"
    local max_results="${5:-50}"

    log_debug "Listing parameters with path='$path', recursive='$recursive', with_values='$with_values'"

    local cmd_args=()

    if [[ -n "$path" ]]; then
        if [[ "$recursive" == "true" ]]; then
            # Use get-parameters-by-path for recursive listing
            cmd_args+=("ssm" "get-parameters-by-path")
            cmd_args+=("--path" "$path")
            cmd_args+=("--recursive")

            if [[ "$with_values" == "true" ]]; then
                cmd_args+=("--with-decryption")
            fi
        else
            # Use describe-parameters with path filter
            cmd_args+=("ssm" "describe-parameters")
            cmd_args+=("--parameter-filters" "Name=BeginsWith,Values=$path")
        fi
    else
        # List all parameters
        cmd_args+=("ssm" "describe-parameters")
    fi

    # Add name filter if specified
    if [[ -n "$name_filter" ]]; then
        if [[ "${cmd_args[1]}" == "describe-parameters" ]]; then
            cmd_args+=("--parameter-filters" "Name=Name,Values=$name_filter")
        fi
    fi

    # Add pagination
    cmd_args+=("--max-items" "$max_results")

    # Execute command
    local result
    if result=$(aws_exec "${cmd_args[@]}" 2>/dev/null); then
        echo "$result"
        return 0
    else
        local exit_code=$?
        case $exit_code in
            254)
                handle_access_denied "list parameters"
                ;;
            *)
                log_error "Failed to list parameters (exit code: $exit_code)"
                return $exit_code
                ;;
        esac
    fi
}

# Get parameter values for listed parameters (when not using get-parameters-by-path)
ssm_param_get_values() {
    local names_json="$1"
    local decrypt="${2:-false}"

    # Extract parameter names from the list output
    local names
    names=$(echo "$names_json" | jq -r '.Parameters[].Name' | head -50)

    if [[ -z "$names" ]]; then
        echo "{\"Parameters\": []}"
        return 0
    fi

    # Get values in batches (AWS limit is 10 parameters per call)
    local all_parameters=()
    local batch=()
    local count=0

    while IFS= read -r name; do
        if [[ -n "$name" ]]; then
            batch+=("$name")
            ((count++))

            if [[ $count -eq 10 ]]; then
                local batch_result
                if batch_result=$(ssm_param_get_batch "${batch[@]}" "$decrypt"); then
                    local params
                    params=$(echo "$batch_result" | jq -r '.Parameters[]')
                    all_parameters+=("$params")
                fi
                batch=()
                count=0
            fi
        fi
    done <<< "$names"

    # Process remaining parameters
    if [[ ${#batch[@]} -gt 0 ]]; then
        local batch_result
        if batch_result=$(ssm_param_get_batch "${batch[@]}" "$decrypt"); then
            local params
            params=$(echo "$batch_result" | jq -r '.Parameters[]')
            all_parameters+=("$params")
        fi
    fi

    # Combine results
    printf '{"Parameters": [%s]}' "$(IFS=','; echo "${all_parameters[*]}")"
}

# Get multiple parameters in a single batch
ssm_param_get_batch() {
    local names=("$@")
    local decrypt="${!#}"  # Last argument
    unset 'names[-1]'      # Remove last element (decrypt flag)

    local cmd_args=("ssm" "get-parameters")

    # Build names array
    local names_json
    names_json=$(printf '%s\n' "${names[@]}" | jq -R . | jq -s .)
    cmd_args+=("--names" "$(echo "$names_json" | jq -r '.[]')")

    if [[ "$decrypt" == "true" ]]; then
        cmd_args+=("--with-decryption")
    fi

    aws_exec "${cmd_args[@]}"
}

#=============================================================
# Single Parameter Operations
#=============================================================

# Get single parameter
ssm_param_get() {
    local name="$1"
    local decrypt="${2:-false}"

    if ! validate_parameter_name "$name"; then
        return 1
    fi

    log_debug "Getting parameter: $name (decrypt=$decrypt)"

    local cmd_args=("ssm" "get-parameter" "--name" "$name")

    if [[ "$decrypt" == "true" ]]; then
        cmd_args+=("--with-decryption")
    fi

    local result
    if result=$(aws_exec "${cmd_args[@]}" 2>/dev/null); then
        echo "$result"
        return 0
    else
        local exit_code=$?
        case $exit_code in
            254)
                if echo "$result" | grep -q "ParameterNotFound"; then
                    handle_parameter_not_found "$name"
                else
                    handle_access_denied "get parameter"
                fi
                ;;
            *)
                log_error "Failed to get parameter '$name' (exit code: $exit_code)"
                return $exit_code
                ;;
        esac
    fi
}

# Set/Update parameter
ssm_param_set() {
    local name="$1"
    local value="$2"
    local type="${3:-}"
    local overwrite="${4:-false}"
    local description="${5:-}"

    if ! validate_parameter_name "$name"; then
        return 1
    fi

    # Auto-detect type if not specified
    if [[ -z "$type" ]]; then
        type=$(auto_detect_parameter_type "$value")
        log_info "Auto-detected parameter type: $type"
    fi

    if ! validate_parameter_type "$type"; then
        return 1
    fi

    log_debug "Setting parameter: $name (type=$type, overwrite=$overwrite)"

    # Check if parameter exists and handle overwrite
    if [[ "$overwrite" != "true" ]]; then
        local existing
        if existing=$(ssm_param_get "$name" false 2>/dev/null); then
            if ! confirm_overwrite "$name"; then
                return 1
            fi
            overwrite="true"
        fi
    fi

    local cmd_args=("ssm" "put-parameter" "--name" "$name" "--value" "$value" "--type" "$type")

    if [[ "$overwrite" == "true" ]]; then
        cmd_args+=("--overwrite")
    fi

    if [[ -n "$description" ]]; then
        cmd_args+=("--description" "$description")
    fi

    local result
    if result=$(aws_exec "${cmd_args[@]}" 2>/dev/null); then
        local version
        version=$(echo "$result" | jq -r '.Version')
        log_info "Successfully set parameter '$name' (version: $version)"

        # Get the ARN for confirmation
        local param_info
        if param_info=$(ssm_param_get "$name" false 2>/dev/null); then
            local arn
            arn=$(echo "$param_info" | jq -r '.Parameter.ARN')
            log_info "Parameter ARN: $arn"
        fi

        return 0
    else
        local exit_code=$?
        case $exit_code in
            254)
                if echo "$result" | grep -q "ParameterAlreadyExists"; then
                    log_error "Parameter '$name' already exists. Use --overwrite to update"
                elif echo "$result" | grep -q "ParameterLimitExceeded"; then
                    handle_parameter_limit_exceeded
                else
                    handle_access_denied "set parameter"
                fi
                ;;
            *)
                log_error "Failed to set parameter '$name' (exit code: $exit_code)"
                return $exit_code
                ;;
        esac
    fi
}

# Delete parameter
ssm_param_delete() {
    local name="$1"
    local force="${2:-false}"

    if ! validate_parameter_name "$name"; then
        return 1
    fi

    # Confirm deletion unless forced
    if [[ "$force" != "true" ]]; then
        if ! confirm_deletion "$name"; then
            return 1
        fi
    fi

    log_debug "Deleting parameter: $name"

    local cmd_args=("ssm" "delete-parameter" "--name" "$name")

    local result
    if result=$(aws_exec "${cmd_args[@]}" 2>/dev/null); then
        log_info "Successfully deleted parameter: $name"
        return 0
    else
        local exit_code=$?
        case $exit_code in
            254)
                if echo "$result" | grep -q "ParameterNotFound"; then
                    handle_parameter_not_found "$name"
                else
                    handle_access_denied "delete parameter"
                fi
                ;;
            *)
                log_error "Failed to delete parameter '$name' (exit code: $exit_code)"
                return $exit_code
                ;;
        esac
    fi
}

#=============================================================
# Export Operations
#=============================================================

# Export parameters under a path
ssm_param_export() {
    local path="$1"
    local recursive="${2:-true}"
    local decrypt="${3:-false}"
    local output_format="${4:-env}"

    if ! validate_parameter_path "$path"; then
        return 1
    fi

    log_debug "Exporting parameters from path: $path (recursive=$recursive, decrypt=$decrypt, format=$output_format)"

    # Get all parameters under the path
    local result
    if result=$(ssm_param_list "$path" "$recursive" "$decrypt" "" 1000); then
        if [[ $(echo "$result" | jq '.Parameters | length') -eq 0 ]]; then
            log_warn "No parameters found under path: $path"
            return 0
        fi

        # Convert to key-value pairs
        local parameters
        parameters=$(echo "$result" | jq -r '
            .Parameters |
            map({(.Name): .Value}) |
            add
        ')

        # Format output
        case "$output_format" in
            "env")
                format_as_env "$parameters"
                ;;
            "json")
                format_as_json "$parameters"
                ;;
            "yaml")
                format_as_yaml "$parameters"
                ;;
            *)
                log_error "Unsupported output format: $output_format"
                return 1
                ;;
        esac

        return 0
    else
        log_error "Failed to export parameters from path: $path"
        return 1
    fi
}

#=============================================================
# Bulk Operations
#=============================================================

# Import parameters from file
ssm_param_import() {
    local file="$1"
    local path_prefix="${2:-}"
    local input_format="${3:-env}"
    local overwrite="${4:-false}"

    if [[ ! -f "$file" ]]; then
        log_error "File not found: $file"
        return 1
    fi

    log_info "Importing parameters from: $file (format: $input_format)"

    local success_count=0
    local error_count=0

    case "$input_format" in
        "env")
            while IFS='=' read -r key value; do
                # Skip comments and empty lines
                [[ "$key" =~ ^[[:space:]]*# ]] && continue
                [[ -z "$key" ]] && continue

                # Build parameter name
                local param_name
                if [[ -n "$path_prefix" ]]; then
                    param_name="${path_prefix%/}/${key}"
                else
                    param_name="/$key"
                fi

                # Set parameter
                if ssm_param_set "$param_name" "$value" "" "$overwrite" "Imported from $file"; then
                    ((success_count++))
                else
                    ((error_count++))
                fi
            done < "$file"
            ;;
        "json")
            local params
            params=$(jq -r 'to_entries[] | "\(.key)=\(.value)"' "$file")

            while IFS='=' read -r key value; do
                local param_name
                if [[ -n "$path_prefix" ]]; then
                    param_name="${path_prefix%/}/${key}"
                else
                    param_name="/$key"
                fi

                if ssm_param_set "$param_name" "$value" "" "$overwrite" "Imported from $file"; then
                    ((success_count++))
                else
                    ((error_count++))
                fi
            done <<< "$params"
            ;;
        *)
            log_error "Unsupported input format: $input_format"
            return 1
            ;;
    esac

    log_info "Import completed. Success: $success_count, Errors: $error_count"

    if [[ $error_count -gt 0 ]]; then
        return 1
    fi

    return 0
}
